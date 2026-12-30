-- Runs adv360-battery.lua against a fake Hammerspoon and a scripted plug/unplug sequence.
-- Usage: luajit hammerspoon/adv360-battery-test.lua   (plain lua 5.4 works too)
-- The first part replays readings recorded on 2026-12-29, where the real level was known.
table.unpack = table.unpack or unpack
local script = (arg[0]:match("(.*/)") or "./") .. "adv360-battery.lua"

local clock, pmset, usb, menuFn, saved, inBar = 1000, "", "", nil, nil, false
os.time = function() return clock end
-- An object whose every method returns itself: enough to stand in for menu bar, canvas, timers.
local function chain()
    local o = {}
    return setmetatable(o, {__index = function() return function() return o end end})
end
hs = {
    execute = function(cmd) return cmd:find("pmset") and pmset or usb end,
    menubar = {new = function(inMenuBar)
        local o = chain()
        inBar = inMenuBar ~= false
        o.setMenu = function(self, fn) menuFn = fn; return self end
        o.isInMenuBar = function() return inBar end
        o.removeFromMenuBar = function(self) inBar = false; return self end
        o.returnToMenuBar = function(self) inBar = true; return self end
        return o
    end},
    timer = {doEvery = chain, doAfter = chain},
    usb = {watcher = {new = chain}},
    canvas = {new = chain},
    styledtext = {defaultFonts = {boldSystem = {name = "x"}}},
    urlevent = {},
    settings = {get = function() return saved end, set = function(_, v) saved = v end},
}

local function setReadings(left, right, leftOnUsb, rightOnUsb)
    pmset = string.format(" -Adv360 Pro (id=1)\t%d%%; \n -Adv360 Pro (id=2)\t%d%%; \n", right, left)
    usb = (leftOnUsb and '"USB Product Name" = "Adv360 Pro"\n' or "") ..
        (rightOnUsb and '"USB Product Name" = "Adv360 Pro rt"\n' or "")
end

local fails = 0
-- Advance the clock, set what the Mac would report, open the menu, compare its two lines.
local function poll(mins, left, right, leftOnUsb, rightOnUsb, wantL, wantR, what)
    clock = clock + mins * 60
    setReadings(left, right, leftOnUsb, rightOnUsb)
    local items = menuFn()
    local function short(title)
        return (title:gsub("^%a+ half%s+", ""):gsub("  ·  charging %(reads (%d+)%%%)", " chg(raw %1)"))
    end
    local l, r = short(items[1].title), short(items[2].title)
    local ok = l == wantL and r == wantR
    if not ok then fails = fails + 1 end
    print((ok and "ok   " or "FAIL ") .. what .. "  ->  L: " .. l .. "   R: " .. r)
end

setReadings(25, 29, false, false)
dofile(script)

print("-- replay of the recorded session, left half --")
poll(0,   25, 29, false, false, "25%", "29%", "both unplugged")
poll(1,   25, 29, true,  false, "about 25% chg(raw 25)", "29%", "left plugged, reading not refreshed yet")
poll(2,   62, 29, true,  false, "about 26% chg(raw 62)", "29%", "reading jumped")
poll(8,   68, 29, true,  false, "about 31% chg(raw 68)", "29%", "a few minutes in")
poll(84,  96, 29, true,  false, "about 73% chg(raw 96)", "29%", "Mac asleep 84 min, reading at the top (real level was 71)")
poll(1,   95, 29, false, false, "73%", "29%", "unplugged, reading only wobbles: keep the estimate")
poll(1,   71, 29, false, false, "71%", "29%", "real reading arrives")

print("-- right half, charged to full --")
poll(1,   71, 29, false, true,  "71%", "about 29% chg(raw 29)", "right plugged, reading not refreshed yet")
poll(2,   71, 70, false, true,  "71%", "about 30% chg(raw 70)", "reading jumped")
poll(120, 71, 97, false, true,  "71%", "about 97% chg(raw 97)", "two hours later, full (real level was 97)")
poll(1,   71, 97, false, false, "71%", "97%", "unplugged while full: reading does not move")
poll(4,   71, 97, false, false, "71%", "97%", "hold over, real reading")

print("-- edge cases --")
poll(1,   71, 97, true,  false, "about 71% chg(raw 71)", "97%", "left plugged again")
poll(2,   96, 97, true,  false, "about 72% chg(raw 96)", "97%", "reading at the top at once: starts from the plug-in level")
dofile(script) -- config reload
poll(10,  96, 97, true,  false, "about 77% chg(raw 96)", "97%", "config reload mid-charge keeps counting")
poll(60,  96, 97, true,  false, "about 96% chg(raw 96)", "97%", "never claims more than the reading")

setReadings(80, 50, true, false)
saved = nil
dofile(script) -- first ever run, left already charging
poll(0,   80, 50, true,  false, "about 43% chg(raw 80)", "50%", "no history: reading minus offset")

print("-- hidden while the keyboard is not connected --")
local function check(ok, what)
    if not ok then fails = fails + 1 end
    print((ok and "ok   " or "FAIL ") .. what)
end
check(inBar, "shown while connected")
poll(1,   80, 50, true,  false, "about 43% chg(raw 80)", "50%", "still charging before it drops off")
clock = clock + 60
pmset = "" -- keyboard gone: pmset lists nothing for it
menuFn()
check(not inBar, "keyboard gone -> item removed from the menu bar")
poll(59,  95, 50, true,  false, "about 73% chg(raw 95)", "50%", "back an hour later: charge during the gap is counted")
check(inBar, "keyboard back -> item returns")
pmset = ""
saved = nil
dofile(script)
check(not inBar, "config loaded with no keyboard -> nothing shown")

print(fails == 0 and "ALL PASS" or (fails .. " FAILED"))
os.exit(fails == 0 and 0 or 1)
