-- macOS menu bar item showing the battery of both Adv360 Pro halves, for Hammerspoon.
-- The Bluetooth menu only ever shows the left half. The item disappears while the keyboard is not connected.
--
-- Needs the firmware in this repo: adv360_left_defconfig turns on battery reporting and passes the
-- right half's level along as a second battery.
--
-- Use: load it from ~/.hammerspoon/init.lua, last in the file so a mistake here can't break the rest:
--   dofile("/path/to/this/repo/hammerspoon/adv360-battery.lua")
-- Check the logic without Hammerspoon: luajit hammerspoon/adv360-battery-test.lua
--
-- Levels are read from `pmset -g accps`, which lists the right half first, then the left. Found by
-- charging only the left half and watching which number rose; if that ever flips, swap kbHalves.
local kbHalves = {"Left half", "Right half"}
-- While a half charges its reading jumps: the firmware derives % from battery voltage, and the charger
-- lifts that voltage. The jump is biggest on a low battery and shrinks to nothing as it fills, so the
-- real level lies between (reading - kbChargeOffset) and the reading. Within that range it is
-- estimated by the clock: level at plug-in plus kbChargePerHour.
-- Calibration knobs, both in % points, {left, right}. Measured 2026-12-29:
--   offset = jump on plugging in a low battery: left 25 -> 62, right 29 -> 70.
--   per hour: left 25 -> 71 real in 93 min; right 29 -> 97 real in under 2 h.
-- To retune: unplug mid-charge and compare the estimate with the number a minute later.
local kbChargeOffset = {37, 41}
local kbChargePerHour = {30, 35}
-- Per half (1 = left, 2 = right): pct = level to show, est = same before rounding, raw = firmware
-- reading, charging = on USB, at = when it was read, hold = estimate kept for a moment after unplugging.
-- Saved in settings so a config reload mid-charge doesn't forget how long it has been charging.
local kbState = hs.settings.get("kbBattery") or {}
kbBatteryMenu = hs.menubar.new(false) -- hidden until the keyboard is seen; global so it isn't garbage collected
local kbMenu -- the dropdown, defined further down

-- One battery pill per half with the percentage cut out of it (charged part solid, the rest faint),
-- a bolt in place of the terminal nub while on USB, and optionally L / R in front. Returned as a
-- template image, so macOS tints it like the built-in menu bar icons (light/dark handled for free).
local function kbIcon(halves, withLetters)
    local ink, faint = {white = 0, alpha = 1}, {white = 0, alpha = 0.4}
    local bold = hs.styledtext.defaultFonts.boldSystem.name
    local H, bw, bh, lw, tail, gap = 16, 26, 13, withLetters and 10 or 0, 7, 5
    local step = lw + bw + tail
    local canvas = hs.canvas.new({x = 0, y = 0, w = #halves * step + (#halves - 1) * gap, h = H})
    local els = {}
    for i, half in ipairs(halves) do
        local pct, charging = half.pct, half.charging
        local x = (i - 1) * (step + gap)
        if withLetters then
            els[#els + 1] = {type = "text", text = ({"L", "R"})[i] or "", textFont = bold, textSize = 10,
                textColor = ink, textAlignment = "center", frame = {x = x, y = 1.25, w = lw - 2, h = 14}}
        end
        x = x + lw
        local pill, radii = {x = x, y = (H - bh) / 2, w = bw, h = bh}, {xRadius = 4, yRadius = 4}
        els[#els + 1] = {type = "rectangle", action = "fill", fillColor = faint, frame = pill, roundedRectRadii = radii}
        els[#els + 1] = {type = "rectangle", action = "clip", -- limit the solid fill to the charged part
            frame = {x = x, y = 0, w = math.max(1, bw * pct / 100), h = H}}
        els[#els + 1] = {type = "rectangle", action = "fill", fillColor = ink, frame = pill, roundedRectRadii = radii}
        els[#els + 1] = {type = "resetClip"}
        els[#els + 1] = {type = "text", text = tostring(pct),
            textFont = bold, textSize = 10, textColor = ink, textAlignment = "center",
            frame = {x = x, y = 1.25, w = bw, h = 14}, compositeRule = "destinationOut"}
        x = x + bw + 1
        if charging then -- bolt
            local coords = {}
            for _, p in ipairs({{4, 0}, {0, 5.8}, {2.7, 5.8}, {2, 10}, {6, 4.2}, {3.3, 4.2}}) do
                coords[#coords + 1] = {x = x + p[1], y = 3 + p[2]}
            end
            els[#els + 1] = {type = "segments", action = "fill", fillColor = ink, closed = true, coordinates = coords}
        else -- terminal nub
            els[#els + 1] = {type = "rectangle", action = "fill", fillColor = faint,
                frame = {x = x, y = H / 2 - 2, w = 1.5, h = 4}, roundedRectRadii = {xRadius = 0.75, yRadius = 0.75}}
        end
    end
    canvas:appendElements(table.unpack(els))
    local image = canvas:imageFromCanvas()
    image:template(true)
    canvas:delete()
    return image
end

local function updateKbBattery()
    local raw, onUsb = {}, {}
    for pct in hs.execute("pmset -g accps"):gmatch("Adv360 Pro[^\n]-(%d+)%%") do
        table.insert(raw, 1, tonumber(pct)) -- prepend: pmset order is right, left; we show left, right
    end
    if #raw == 0 then
        -- Keyboard not connected: no menu bar item at all. kbState is left alone, so charging that
        -- began before it dropped off is still counted when it comes back.
        if kbBatteryMenu:isInMenuBar() then kbBatteryMenu:removeFromMenuBar() end
        return
    end
    -- ponytail: "charging" = that half is plugged into this Mac's USB. The keyboard doesn't report
    -- charge state over Bluetooth, so a wall charger or another computer goes unnoticed.
    -- Over USB the left half is named "Adv360 Pro" and the right "Adv360 Pro rt" (ZMK_KEYBOARD_NAME).
    for suffix in hs.execute("ioreg -r -c IOUSBHostDevice -l -w0"):gmatch('"USB Product Name" = "Adv360 Pro([^"]*)"') do
        onUsb[suffix == "" and 1 or 2] = true
    end
    -- ponytail: constant charge rate and a fixed worst-case offset per half. Rough; the number shown a
    -- minute after unplugging is the real one. Upgrade path: learn both knobs from each unplug correction.
    -- The keyboard only sends a new reading about once a minute, so right after plugging or unplugging
    -- the reading still belongs to the old state. Hence the start level and the hold below.
    local prev, now = kbState, os.time()
    kbState = {}
    for i, level in ipairs(raw) do
        local was = prev[i] or {}
        local half = {raw = level, charging = onUsb[i] or false, at = now}
        if half.charging then
            -- Carry on from the last estimate, or from the level it had when plugged in if that was
            -- read recently; add charge by wall clock, so time the Mac spent asleep counts too.
            local start = was.charging and (was.est or was.pct) or (was.at and now - was.at < 900 and was.pct) or 0
            local gained = was.charging and (now - was.at) / 3600 * (kbChargePerHour[i] or 30) or 0
            half.est = math.min(level, math.max(level - (kbChargeOffset[i] or 0), start + gained))
            half.pct = math.floor(half.est)
        elseif was.charging or was.hold then
            -- Just unplugged: keep the estimate until the inflated reading is replaced (3 min at most).
            -- A point or two of wobble is not the replacement; the real drop is far bigger.
            local hold = was.hold or {raw = was.raw, pct = was.pct, till = now + 180}
            if math.abs(level - hold.raw) <= 3 and now < hold.till then
                half.hold, half.pct = hold, hold.pct
            else
                half.pct = level
            end
        else
            half.pct = level
        end
        kbState[i] = half
    end
    hs.settings.set("kbBattery", kbState)
    if not kbBatteryMenu:isInMenuBar() then
        kbBatteryMenu:returnToMenuBar()
        kbBatteryMenu:setMenu(kbMenu)
    end
    kbBatteryMenu:setIcon(kbIcon(kbState, true)):setTitle("")
end

kbMenu = function()
    updateKbBattery() -- fresh numbers every time the menu opens
    local items = {}
    for i, half in ipairs(kbState) do
        local name = kbHalves[i] or "Battery " .. i
        local title = string.format("%s   %d%%", name, half.pct)
        if half.charging then
            title = string.format("%s   about %d%%  ·  charging (reads %d%%)", name, half.pct, half.raw)
        end
        items[#items + 1] = {title = title, image = kbIcon({half}, false)}
    end
    items[#items + 1] = {title = "-"}
    items[#items + 1] = {title = "Bluetooth Settings…", fn = function()
        hs.urlevent.openURL("x-apple.systempreferences:com.apple.BluetoothSettings")
    end}
    return items
end
-- Every minute: the level moves slowly, but this is also what notices the keyboard connecting or
-- dropping off, and both checks are cheap.
kbBatteryTimer = hs.timer.doEvery(60, updateKbBattery)
kbUsbWatcher = hs.usb.watcher.new(function(event) -- show/hide the bolt as soon as a half is (un)plugged
    if (event.productName or ""):find("Adv360 Pro", 1, true) then
        -- once now for the bolt, once more after the keyboard has sent a fresh reading; global so the
        -- timers aren't garbage collected before they fire
        kbRepoll = {hs.timer.doAfter(1, updateKbBattery), hs.timer.doAfter(90, updateKbBattery)}
    end
end):start()

updateKbBattery()
