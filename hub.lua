--[[
    VFX HUB [2WINVISUALS]
    ---------------------------------------------------------------
    One effect browser for every 2WINVISUALS pack. The Hub itself knows no
    effects: it discovers installed packs and optional add-on modules at
    startup, merges them, and offers the rest in the Add-ons tab.

    Install layout (next to this script):
        2WIN VFX Hub/
          Packs/<pack-id>/pack.txt      one folder per owned product
          Packs/<pack-id>/presets.drb   that pack's adjustment-clip presets
          Packs/<pack-id>/...           thumbnails, previews, clip FX, media
          Modules/<id>.hubmodule        optional add-ons (e.g. Auto VFX)
          Store.txt                     products shown in the Add-ons tab
          UI/logo.png, UI/window_icon.ico

    pack.txt (plain data, never executed):
        name    = MV Essentials 1
        version = 1.0
        order   = 10
        drb     = presets.drb
        bin     = 2WIN VFX Hub - MV Essentials 1
        [effects]
        Defocus Pre | BLURS
        Speed Ramp Pre | CLIP FX | clip
        Smoke Overlay | OVERLAYS | media | Media/smoke.mov
        [store]
        auto-vfx | Auto VFX | Scatter effects over every cut | https://... | module

    Effect kinds: preset (default; a clip of that name in the pack's bin:
    adjustment clips, Fusion titles, generators), clip (duplicates the shot
    and applies Packs/<id>/ClipFX/<name>.setting), carrier (a Fusion
    Generator preset holding the effect's macro, laid over the shot and fed the
    shot's whole file), media (imports the file and lays it on the track above).

    Run from:  Workspace > Scripts > Utility > VFX HUB
    (that script is a small launcher; this file is 2WIN VFX Hub/Core/hub.lua)
]]

-- The Hub's own version. release_hub.py sets it; remote updates compare it.
local HUB_VERSION = "1.9.20"

-- Where the Hub checks for updates and the product list. A remote.txt next to
-- the Packs folder overrides it (used for testing).
local REMOTE_BASE = "https://raw.githubusercontent.com/2WINVISUALS/hub-catalog/main"

local ui   = fu and fu.UIManager
-- Resolve closing or crashing can leave no window system: stop quietly. Returning (not
-- erroring) keeps the launcher from mistaking it for a broken update and rolling back.
if not ui then
    print("VFX HUB: Resolve's window system isn't ready - open the Hub again once Resolve has fully started")
    do return end
end
local disp = bmd.UIDispatcher(ui)

--------------------------------------------------------------------
-- Paths
--------------------------------------------------------------------

local LAUNCH_ARGS = { ... }
local HUB_DIR = LAUNCH_ARGS[1]
if type(HUB_DIR) ~= "string" then
    -- run directly (not via the launcher): Core/hub.core -> its parent folder
    local src = debug.getinfo(1, "S").source:gsub("^@", "")
    HUB_DIR = src:match("^(.*)[/\\][^/\\]-[/\\][^/\\]-$")
end
local CORE_DIR   = HUB_DIR .. "/Core"
local PACKS_DIR  = HUB_DIR .. "/Packs"
local MODULE_DIR = HUB_DIR .. "/Modules"
local STORE_FILE = HUB_DIR .. "/Store.txt"
local FAV_FILE   = HUB_DIR .. "/Favourites.txt"
local LOGO       = HUB_DIR .. "/UI/logo.png"
local LOGO_ANIM  = HUB_DIR .. "/UI/logo_anim"   -- animated header (played once on open), if installed
local ICON       = HUB_DIR .. "/UI/window_icon.ico"
local STORE_HOME = "https://store.2winvisuals.com"

local function urlPath(p)
    return "file:///" .. p:gsub("\\", "/"):gsub(" ", "%%20")
end

local function fileExists(p)
    local f = io.open(p, "r")
    if f then f:close() return true end
    return false
end

local function trim(s) return (s:gsub("^%s*(.-)%s*$", "%1")) end

local function displayName(name)
    return (name:gsub("^[Mm][Vv]2%s+", ""):gsub("[Ff][Ll][Kk][Rr]", "Flicker"))
end

-- readdir returns string-keyed "Pattern"/"Parent" entries too: ipairs only.
local function listDir(pattern)
    local out = {}
    local ok, entries = pcall(function() return bmd.readdir(pattern) end)
    if ok and type(entries) == "table" then
        for _, entry in ipairs(entries) do
            local name = type(entry) == "table" and entry.Name or entry
            local isDir = type(entry) == "table" and entry.IsDir
            if type(name) == "string" then out[#out + 1] = { name = name, dir = isDir } end
        end
    end
    return out
end

-- A name that is safe as a single path component: no separators, no "..".
local function safeName(s)
    return type(s) == "string" and s ~= "" and not s:find("[/\\:%*%?\"<>|]") and not s:find("%.%.")
end

-- Store links come from our own data files, but they still only ever reach
-- the shell as a quoted https URL with a conservative character set.
local function safeUrl(u)
    return type(u) == "string" and u:match("^https://[%w%-%._~:/%?#@!%$&%(%)%*%+,;=%%]+$") ~= nil
end

--------------------------------------------------------------------
-- Remote: product list + Hub updates
--------------------------------------------------------------------

local function readAll(p)
    local f = io.open(p, "rb"); if not f then return nil end
    local d = f:read("*a"); f:close(); return d
end
local function writeAll(p, d)
    local f = io.open(p, "wb"); if not f then return false end
    f:write(d); f:close(); return true
end

do
    local o = readAll(HUB_DIR .. "/remote.txt")
    o = o and o:match("^%s*(%S+)")
    if o and (o:match("^https://") or o:match("^http://127%.0%.0%.1[:/]")) then REMOTE_BASE = o:gsub("/+$", "") end
end

-- The launcher's file name in Scripts/Utility (its data folder stays "2WIN VFX Hub").
local LAUNCHER_NAME = "VFX HUB.lua"
-- The launcher this core expects: a copy of core/launcher.lua (the build checks they match).
local LAUNCHER_SOURCE = [==[
--[[
    VFX HUB [2WINVISUALS]
    Run from:  Workspace > Scripts > Utility > VFX HUB

    This small launcher starts the Hub from "2WIN VFX Hub/Core/hub.core" (not .lua,
    so Resolve's Scripts menu doesn't list it). The Hub updates itself by replacing
    that file (keeping the previous one as hub_prev.core). If a new version ever
    fails to start, the launcher puts the previous version back and runs it, so an
    update can never leave the Hub broken.
]]

local function scriptDir()
    local src = debug.getinfo(1, "S").source:gsub("^@", "")
    return src:match("^(.*)[/\\][^/\\]-$")
end

local ROOT = scriptDir() .. "/2WIN VFX Hub"
local CORE = ROOT .. "/Core"

-- While Resolve is starting up or shutting down there may be no window system. Nothing
-- can run then, and it's not the Hub's fault: stop here instead of rolling back.
if not (fu and fu.UIManager) then
    print("VFX HUB: Resolve isn't ready - open the Hub again once Resolve has fully started")
    return
end

local function readAll(p)
    local f = io.open(p, "rb"); if not f then return nil end
    local d = f:read("*a"); f:close(); return d
end
local function writeAll(p, d)
    local f = io.open(p, "wb"); if not f then return false end
    f:write(d); f:close(); return true
end
local function note(msg)
    writeAll(ROOT .. "/last_launch.txt", os.date("%Y-%m-%d %H:%M:%S") .. "  " .. msg .. "\n")
end

local function run(path)
    local chunk, err = loadfile(path)
    if not chunk then return false, err end
    return xpcall(function() return chunk(ROOT) end, function(e) return debug.traceback(tostring(e), 2) end)
end

-- A hub.lua is newer than hub.core: an older Hub version saved its update under that
-- name. The Hub renames it to hub.core when it starts.
local MAIN = readAll(CORE .. "/hub.lua") and (CORE .. "/hub.lua") or (CORE .. "/hub.core")
local failedVer = readAll(CORE .. "/version.txt") or "?"   -- read before the run: an update can replace it meanwhile
local ok, err = run(MAIN)
if ok then os.remove(CORE .. "/failed_once.txt") return end

-- Resolve was closed with the Hub still open ("GetEvent" is the window system going away): the
-- Hub had started fine, so this is not a failed start and must never lead to a rollback.
local okUI, hasUI = pcall(function() return fu.UIManager ~= nil end)
if not (okUI and hasUI) or tostring(err):find("'GetEvent'", 1, true) then
    os.remove(CORE .. "/failed_once.txt")
    note("Resolve was closed while the Hub was open")
    return
end
-- A newer version was installed while this (older) Hub was open: its error says nothing about the new one.
if (readAll(CORE .. "/version.txt") or "?") ~= failedVer then
    note("an older open Hub stopped after an update: " .. tostring(err))
    return
end

-- One failure can just be Resolve crashing under the Hub. Roll back only when
-- the same version fails on two starts in a row (a broken update fails every time).
if readAll(CORE .. "/failed_once.txt") ~= failedVer then
    writeAll(CORE .. "/failed_once.txt", failedVer)
    note("Hub failed once, will try again next time: " .. tostring(err))
    print("VFX HUB could not start (" .. tostring(err) .. ") - please open it again")
    return
end
os.remove(CORE .. "/failed_once.txt")

-- The current version failed. Fall back to the previous one, if there is one.
local prev = readAll(CORE .. "/hub_prev.core")
if prev then
    local bad = readAll(MAIN)
    if bad then writeAll(CORE .. "/hub_failed.core", bad) end
    -- remember the failed version so the Hub doesn't offer it again
    local badVer = readAll(CORE .. "/version.txt")
    if badVer then writeAll(CORE .. "/skip_version.txt", badVer) end
    writeAll(CORE .. "/hub.core", prev)
    if MAIN ~= CORE .. "/hub.core" then os.remove(MAIN) end
    local prevVer = readAll(CORE .. "/version_prev.txt")
    if prevVer then writeAll(CORE .. "/version.txt", prevVer) end
    writeAll(CORE .. "/rolled_back.txt", tostring(err))
    note("Hub failed, rolled back to previous version: " .. tostring(err))
    local ok2, err2 = run(CORE .. "/hub.core")
    if not ok2 then note("previous version also failed: " .. tostring(err2)); print("VFX HUB could not start: " .. tostring(err2)) end
else
    note("Hub failed: " .. tostring(err))
    print("VFX HUB could not start: " .. tostring(err))
end
]==]

-- Installs from before the rename kept the core as Core/hub.lua (and hub_prev.lua after an
-- update), which Resolve lists in its Scripts menu. When an old launcher starts this version
-- from hub.lua, move the files to .core and bring the launcher up to date, so from the next
-- start only "VFX HUB" is in the menu. Only for a launcher start of the installed Hub.
-- Older launcher names: "2WIN VFX Hub.lua", and "VFX HUB [2WINVISUALS].lua" (v1.7.4 - Resolve
-- can't list a script with [ ] in its name). Write the current one, then drop the old ones.
if type(LAUNCH_ARGS[1]) == "string" then
    pcall(function()
        local norm = function(p) return (p:gsub("\\", "/"):lower()) end
        local running = norm(debug.getinfo(1, "S").source:gsub("^@", ""))
        local fromLua = running == norm(CORE_DIR .. "/hub.lua")
        for _, name in ipairs({ "hub", "hub_prev", "hub_failed" }) do
            local old, new = CORE_DIR .. "/" .. name .. ".lua", CORE_DIR .. "/" .. name .. ".core"
            local d = readAll(old)
            if d then
                -- the running hub.lua is this (newest) version; otherwise never overwrite a .core
                local keep = (name == "hub") and not fromLua or (name ~= "hub" and fileExists(new))
                if keep or writeAll(new, d) then os.remove(old) end
            end
        end
        local path = HUB_DIR:gsub("[/\\][^/\\]*$", "") .. "/" .. LAUNCHER_NAME
        local olds = { HUB_DIR .. ".lua", HUB_DIR:gsub("[/\\][^/\\]*$", "") .. "/VFX HUB [2WINVISUALS].lua" }
        local have = readAll(path)
        local hadOld = false
        for _, o in ipairs(olds) do if readAll(o) then hadOld = true end end
        if (have or hadOld) and (not have or (have:gsub("\r\n", "\n")) ~= LAUNCHER_SOURCE) then
            have = writeAll(path, LAUNCHER_SOURCE)
        end
        if have then for _, o in ipairs(olds) do if readAll(o) then os.remove(o) end end end
    end)
end

-- SHA-256 (LuaJIT bit ops), to verify downloaded updates.
local sha256
do
    local bit = require("bit")
    local band, bor, bxor, bnot, rshift, lshift, ror =
        bit.band, bit.bor, bit.bxor, bit.bnot, bit.rshift, bit.lshift, bit.ror
    local K = {
        0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
        0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
        0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
        0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
        0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
        0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
        0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
        0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2 }
    sha256 = function(msg)
        local len = #msg
        msg = msg .. "\128" .. string.rep("\0", (55 - len) % 64)
        local bits = len * 8
        local hi, lo = math.floor(bits / 4294967296), bits % 4294967296
        msg = msg .. string.char(rshift(hi, 24) % 256, rshift(hi, 16) % 256, rshift(hi, 8) % 256, hi % 256,
                                 math.floor(lo / 16777216) % 256, math.floor(lo / 65536) % 256, math.floor(lo / 256) % 256, lo % 256)
        local H = { 0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19 }
        local w = {}
        for chunk = 1, #msg, 64 do
            for i = 0, 15 do
                local a, b, c, d = msg:byte(chunk + i * 4, chunk + i * 4 + 3)
                w[i] = bor(lshift(a, 24), lshift(b, 16), lshift(c, 8), d)
            end
            for i = 16, 63 do
                local s0 = bxor(ror(w[i-15], 7), ror(w[i-15], 18), rshift(w[i-15], 3))
                local s1 = bxor(ror(w[i-2], 17), ror(w[i-2], 19), rshift(w[i-2], 10))
                w[i] = w[i-16] + s0 + w[i-7] + s1
            end
            local a, b, c, d, e, f, g, h = H[1], H[2], H[3], H[4], H[5], H[6], H[7], H[8]
            for i = 0, 63 do
                local S1 = bxor(ror(e, 6), ror(e, 11), ror(e, 25))
                local ch = bxor(band(e, f), band(bnot(e), g))
                local t1 = h + S1 + ch + K[i + 1] + w[i]
                local S0 = bxor(ror(a, 2), ror(a, 13), ror(a, 22))
                local maj = bxor(band(a, b), band(a, c), band(b, c))
                local t2 = S0 + maj
                h, g, f, e, d, c, b, a = g, f, e, bit.tobit(d + t1), c, b, a, bit.tobit(t1 + t2)
            end
            H[1], H[2], H[3], H[4] = bit.tobit(H[1] + a), bit.tobit(H[2] + b), bit.tobit(H[3] + c), bit.tobit(H[4] + d)
            H[5], H[6], H[7], H[8] = bit.tobit(H[5] + e), bit.tobit(H[6] + f), bit.tobit(H[7] + g), bit.tobit(H[8] + h)
        end
        local out = {}
        for i = 1, 8 do out[i] = bit.tohex(H[i]) end
        return table.concat(out)
    end
end

-- Downloads url to dest. Windows: urlmon directly (no console window);
-- elsewhere: curl. Returns true on success.
local download
do
    local okFfi, ffi = pcall(require, "ffi")
    local urlmon
    if okFfi and ffi.os == "Windows" then
        pcall(function()
            ffi.cdef[[
                long __stdcall URLDownloadToFileW(void*, const uint16_t*, const uint16_t*, unsigned long, void*);
            ]]
        end)
        pcall(function() ffi.cdef[[ int __stdcall MultiByteToWideChar(unsigned int, unsigned long, const char*, int, uint16_t*, int); ]] end)
        local ok, lib = pcall(ffi.load, "urlmon")
        if ok then urlmon = lib end
    end
    local function wide(text)
        local k32 = ffi.C
        local n = k32.MultiByteToWideChar(65001, 0, text, -1, nil, 0)
        local out = ffi.new("uint16_t[?]", n)
        k32.MultiByteToWideChar(65001, 0, text, -1, out, n)
        return out
    end
    download = function(url, dest)
        os.remove(dest)
        -- a unique query defeats the Windows internet cache
        local u = url .. (url:find("?", 1, true) and "&" or "?") .. "t=" .. os.time() .. math.random(100000)
        if urlmon then
            local hr = urlmon.URLDownloadToFileW(nil, wide(u), wide((dest:gsub("/", "\\"))), 0, nil)
            return hr == 0 and readAll(dest) ~= nil
        end
        if not safeUrl(u) and not u:match("^http://127%.0%.0%.1") then return false end
        os.execute('curl -s -f -L --max-time 8 -o "' .. dest .. '" "' .. u .. '"')
        return readAll(dest) ~= nil
    end
end

local function versionParts(v)
    local t = {}
    for n in tostring(v or ""):gmatch("%d+") do t[#t + 1] = tonumber(n) end
    return t
end
local function newerThan(a, b)   -- is version a newer than b?
    local x, y = versionParts(a), versionParts(b)
    for i = 1, math.max(#x, #y) do
        local p, q = x[i] or 0, y[i] or 0
        if p ~= q then return p > q end
    end
    return false
end

-- Remote hub.txt: "version = 1.1", "sha256 = ...", "file = hub.lua", then
-- "notes = ..." lines (each one a bullet).
local function parseRelease(text)
    local r = { notes = {} }
    for line in (text or ""):gmatch("[^\r\n]+") do
        local k, v = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
        if k == "notes" then r.notes[#r.notes + 1] = v
        elseif k then r[k:lower()] = v end
    end
    if not (r.version and r.sha256 and r.file and safeName(r.file)) then return nil end
    return r
end

local TMP_DIR = CORE_DIR
local update = { state = "idle" }   -- idle | current | available | offline | installed | failed

local function checkForUpdates()
    local tmp = TMP_DIR .. "/.release.txt"
    if not download(REMOTE_BASE .. "/hub.txt", tmp) then
        update = { state = "offline" }
        return update
    end
    local rel = parseRelease(readAll(tmp)); os.remove(tmp)
    if not rel then update = { state = "offline" } return update end
    -- a version that failed to start here once is not offered again
    local skip = readAll(CORE_DIR .. "/skip_version.txt")
    skip = skip and skip:match("^%s*(%S+)")
    local offer = newerThan(rel.version, HUB_VERSION) and rel.version ~= skip
    update = { state = offer and "available" or "current", release = rel }
    return update
end

-- Downloads, verifies, keeps the current version as hub_prev.core, swaps in.
local function installUpdate()
    local rel = update.release
    if not rel then return false, "no update to install" end
    local tmp = CORE_DIR .. "/.hub_download.tmp"
    if not download(REMOTE_BASE .. "/" .. rel.file, tmp) then return false, "download failed - check your connection" end
    local data = readAll(tmp)
    if not data or sha256(data) ~= rel.sha256:lower() then os.remove(tmp) return false, "download was corrupted - nothing was changed" end
    local chunk = loadfile(tmp)
    if not chunk then os.remove(tmp) return false, "update file is invalid - nothing was changed" end
    local current = readAll(CORE_DIR .. "/hub.core")
    if current then
        writeAll(CORE_DIR .. "/hub_prev.core", current)
        writeAll(CORE_DIR .. "/version_prev.txt", HUB_VERSION)
    end
    if not writeAll(CORE_DIR .. "/hub.core", data) then os.remove(tmp) return false, "could not write the update" end
    writeAll(CORE_DIR .. "/version.txt", rel.version)
    os.remove(tmp)
    update.state = "installed"
    return true
end

-- The product list: the copy shipped with the Hub, then the last one
-- downloaded, then a fresh download when online.
local CATALOG_CACHE = HUB_DIR .. "/catalog_cache.txt"
local function refreshCatalog()
    local tmp = HUB_DIR .. "/.catalog.txt"
    if download(REMOTE_BASE .. "/catalog.txt", tmp) then
        local d = readAll(tmp)
        if d and d:find("|", 1, true) then writeAll(CATALOG_CACHE, d) end
        os.remove(tmp)
        return true
    end
    return false
end

--------------------------------------------------------------------
-- Pack discovery (plain data only)
--------------------------------------------------------------------

local PACKS = {}          -- ordered list of installed packs
local STORE = {}          -- products for the Add-ons tab, by id
local STORE_ORDER = {}

-- Top-level sections group the categories. A pack may place its own categories
-- with a [sections] block ("LYRIC FX = TEXT"); anything unassigned is an EFFECT.
local SECTION_ORDER = { "EFFECTS", "CLIP FX", "TEXT", "OVERLAYS" }   -- clip FX before text (user, 2026-11-11)
local DEFAULT_SECTION = { TITLES = "TEXT", ["LYRIC EFFECTS"] = "TEXT", LYRICS = "TEXT",
                          ["CLIP FX"] = "CLIP FX", OVERLAYS = "OVERLAYS" }
local PACK_SECTIONS = {}
local function sectionOf(cat)
    return PACK_SECTIONS[cat] or DEFAULT_SECTION[cat] or "EFFECTS"
end

-- Effect-type order for the list and the category buttons: ALL shows the effects
-- grouped by type in this order (alphabetical inside a type); unknown types follow
-- the known ones of their section, in the order packs introduce them.
local CATEGORY_ORDER = { "FLASHES", "SHAKES", "BLURS", "TRANSFORMS", "MOVES", "1 FRAMERS", "FLICKERS",
                         "DISTORTIONS", "DISSOLVES", "CLIP FX", "TITLES", "LYRIC EFFECTS", "LYRICS", "OVERLAYS" }
local CATEGORY_RANK = {}
for i, c in ipairs(CATEGORY_ORDER) do CATEGORY_RANK[c] = i end
local function sectionRank(sec)
    for i, s in ipairs(SECTION_ORDER) do if s == sec then return i end end
    return #SECTION_ORDER + 1
end

local function addStoreLine(line)
    -- id | name | description | store URL | kind [| image URL | ...]. Columns past the ones this
    -- version knows are ignored (not rejected), so the list can grow (product images, 1.7.3+)
    -- without older Hubs dropping products.
    local f = {}
    for field in (line .. "|"):gmatch("(.-)|") do f[#f + 1] = trim(field) end
    local id, name, desc, url, kind, image = f[1], f[2], f[3], f[4], f[5] or "", f[6]
    if not (id and safeName(id) and name and name ~= "" and url and safeUrl(url)) then return end
    kind = (kind ~= nil and kind ~= "") and kind:lower() or "pack"
    -- "pack,soon" / "module,soon": listed as COMING SOON (older Hubs just see a product)
    local soon = kind:find("soon", 1, true) ~= nil
    kind = kind:gsub("[,%s]*soon", ""):gsub("^[,%s]+", "")
    if kind == "" then kind = "pack" end
    if not STORE[id] then STORE_ORDER[#STORE_ORDER + 1] = id end
    STORE[id] = { id = id, name = name, desc = desc or "", url = url, kind = kind, soon = soon,
                  image = (image and image ~= "" and safeUrl(image)) and image or nil }
end

local function readPack(id)
    local dir = PACKS_DIR .. "/" .. id
    local f = io.open(dir .. "/pack.txt", "r")
    if not f then return nil end
    local pack = { id = id, dir = dir, name = id, order = 100, effects = {}, drb = "presets.drb" }
    local section = "head"
    for raw in f:lines() do
        local line = trim((raw:gsub("\r$", "")))
        if line == "" or line:sub(1, 1) == "#" then
            -- skip
        elseif line:lower() == "[effects]" then section = "effects"
        elseif line:lower() == "[store]" then section = "store"
        elseif line:lower() == "[sections]" then section = "sections"
        elseif section == "sections" then
            local cat, sec = line:match("^(.-)%s*=%s*(.-)$")
            if cat and cat ~= "" and sec ~= "" and #sec <= 20 then PACK_SECTIONS[cat:upper()] = sec:upper() end
        elseif section == "head" then
            local k, v = line:match("^([%w_]+)%s*=%s*(.-)$")
            if k then pack[k:lower()] = v end
        elseif section == "store" then
            addStoreLine(line)
        else
            local fields = {}
            for field in (line .. "|"):gmatch("(.-)|") do fields[#fields + 1] = trim(field) end
            local name, cat, kind, extra = fields[1], fields[2], (fields[3] or ""):lower(), fields[4]
            if safeName(name) then
                if kind == "" then kind = "preset" end
                pack.effects[#pack.effects + 1] = {
                    name = name, category = (cat and cat ~= "") and cat:upper() or "OTHER",
                    kind = kind, extra = extra,
                }
            end
        end
    end
    f:close()
    -- order.txt (optional, "Zoom = 1" per line): an effect's place inside its tab (lower first); a separate
    -- file so Hubs that predate it never see it. Unlisted effects follow, A-Z.
    pack.pos = {}
    local of = io.open(dir .. "/order.txt", "r")
    if of then
        for raw in of:lines() do
            local n, v = trim((raw:gsub("\r$", ""))):match("^(.-)%s*=%s*(%d+)$")
            if n and n ~= "" then pack.pos[n:lower()] = tonumber(v) end
        end
        of:close()
    end
    pack.order = tonumber(pack.order) or 100
    if not safeName(pack.drb) then pack.drb = "presets.drb" end
    pack.drbPath = dir .. "/" .. pack.drb
    pack.bin = (pack.bin and pack.bin ~= "") and pack.bin or ("2WIN VFX Hub - " .. pack.name)
    -- "old_names = A | B" (optional): names the pack had before, so projects made then keep using
    -- their bin (Resolve's scripting can't rename folders). Without it, nothing changes.
    pack.oldNames = {}
    for n in ((pack.old_names or "") .. "|"):gmatch("(.-)|") do
        n = trim(n)
        if n ~= "" and n ~= pack.name then pack.oldNames[#pack.oldNames + 1] = n end
    end
    return pack
end

local function loadStoreFile(path)
    local f = io.open(path, "r")
    if not f then return end
    for raw in f:lines() do
        local line = trim((raw:gsub("\r$", "")))
        if line ~= "" and line:sub(1, 1) ~= "#" then addStoreLine(line) end
    end
    f:close()
end

local function discoverPacks()
    PACKS, STORE, STORE_ORDER, PACK_SECTIONS = {}, {}, {}, {}
    -- the online product list (last good download) replaces the shipped copy
    loadStoreFile(fileExists(CATALOG_CACHE) and CATALOG_CACHE or STORE_FILE)
    for _, entry in ipairs(listDir(PACKS_DIR .. "/*")) do
        if safeName(entry.name) and fileExists(PACKS_DIR .. "/" .. entry.name .. "/pack.txt") then
            local pack = readPack(entry.name)
            if pack and #pack.effects > 0 then PACKS[#PACKS + 1] = pack end
        end
    end
    -- "hidden_if = <pack id>" (pack.txt): a free pack steps aside once the paid pack that contains
    -- its effects is installed, so the browser never lists them twice
    local kept = {}
    for _, p in ipairs(PACKS) do
        local by = p.hidden_if
        if not (by and by ~= "" and safeName(by) and by ~= p.id and fileExists(PACKS_DIR .. "/" .. by .. "/pack.txt")) then
            kept[#kept + 1] = p
        end
    end
    PACKS = kept
    table.sort(PACKS, function(a, b)
        if a.order ~= b.order then return a.order < b.order end
        return a.name:lower() < b.name:lower()
    end)
end

local function ownsProduct(product)
    if product.kind == "module" then return fileExists(MODULE_DIR .. "/" .. product.id .. ".hubmodule") end
    return fileExists(PACKS_DIR .. "/" .. product.id .. "/pack.txt")
end

--------------------------------------------------------------------
-- Catalogue
--------------------------------------------------------------------

-- "Zoom Pre" and "Zoom Post" are two variants of one effect; the base name is
-- what the list shows and the buttons choose between.
local function splitVariant(name)
    local base = name:match("^(.-)%s+Pre$")
    if base then return base, "PRE" end
    base = name:match("^(.-)%s+Post$")
    if base then return base, "POST" end
    return name, "ONLY"
end

local animationCache = {}
local function loadAnimation(folder)
    local f = io.open(folder .. "/animation.txt", "r")
    if not f then return nil end
    local count, fps = tonumber(f:read("*l")), tonumber(f:read("*l")); f:close()
    if not count or count < 1 or count > 6000 or not fps or fps <= 0 or fps > 120 then return nil end
    if animationCache[folder] then return animationCache[folder] end
    local frames = {}
    for i = 1, count do
        local path = folder .. "/" .. string.format("frame%03d.png", i)
        if not fileExists(path) then return nil end
        frames[i] = ui:Icon{ File = path }
    end
    local animation = { frames = frames, fps = fps, count = count }
    animationCache[folder] = animation
    return animation
end

local CATALOGUE, CATEGORIES = {}, {}

local function buildCatalogue()
    CATALOGUE, CATEGORIES = {}, {}
    local seenName, seenCat = {}, {}
    for _, pack in ipairs(PACKS) do
        for _, e in ipairs(pack.effects) do
            if not seenName[e.name:lower()] then
                seenName[e.name:lower()] = true
                local base, variant = splitVariant(e.name)
                local png = pack.dir .. "/" .. e.name .. ".png"
                local gif = pack.dir .. "/" .. e.name .. ".gif"
                local fallback = pack.dir .. "/Previews/" .. base .. ".png"
                if not fileExists(png) and fileExists(fallback) then png = fallback end
                local effect = {
                    name = e.name, base = base, cat = variant, category = e.category,
                    kind = e.kind, pack = pack,
                    animation = loadAnimation(pack.dir .. "/Animations/" .. e.name),
                    preview = fileExists(gif) and gif or (fileExists(png) and png or nil),
                    thumb = fileExists(png) and png or nil,
                }
                if e.kind == "clip" then
                    effect.clip = true
                    effect.setting = pack.dir .. "/ClipFX/" .. e.name .. ".setting"
                    -- "clip | direct": Pre/Post go on the clip itself, never on a duplicate
                    effect.onClip = (e.extra or ""):lower():match("^%s*direct%s*$") ~= nil
                    -- "clip | 6": Pre/Post duplicate only the 6 frames at the cut (Echo Trails), not the whole shot
                    effect.clipLen = tonumber((e.extra or ""):match("^%s*(%d+)%s*$"))
                elseif e.kind == "copy" then
                    effect.clip, effect.copyfx = true, true   -- carrier over a copy of the shot (Bins.copyFx)
                elseif e.kind == "carrier" then
                    effect.clip, effect.carrier = true, true
                elseif e.kind == "transition" then
                    -- "transition | Ink Dissolve@12": a Fusion transition from the drfx (Edit/Transitions), placed at
                    -- the cut with AddTransition (Resolve 21): PRE ends at the cut, POST starts there, BOTH centres on it
                    local tname, tlen = (e.extra or ""):match("^%s*(.-)%s*@%s*(%d+)%s*$")
                    effect.transition = (tname and tname ~= "") and tname or base
                    effect.transLen = tonumber(tlen) or 12
                elseif e.kind == "feed" then
                    -- "feed": an ordinary adjustment-clip Pre / Post that also gets the OTHER shot at the cut (Ink Dissolve:
                    -- the next shot for a Pre, the previous one for a Post), see Bins.inkFeed
                    effect.feed = true
                elseif e.kind == "media" then
                    local rel = e.extra or ""
                    local okPath = rel ~= "" and not rel:find("%.%.") and not rel:find("^[/\\]") and not rel:find(":")
                    effect.media = okPath and (pack.dir .. "/" .. rel) or nil
                end
                CATALOGUE[#CATALOGUE + 1] = effect
                if not seenCat[e.category] then
                    seenCat[e.category] = true
                    CATEGORIES[#CATEGORIES + 1] = e.category
                end
            end
        end
    end
    local seen = {}
    for i, c in ipairs(CATEGORIES) do seen[c] = i end
    table.sort(CATEGORIES, function(a, b)
        local sa, sb = sectionRank(sectionOf(a)), sectionRank(sectionOf(b))
        if sa ~= sb then return sa < sb end
        local ra, rb = CATEGORY_RANK[a] or (100 + seen[a]), CATEGORY_RANK[b] or (100 + seen[b])
        return ra < rb
    end)
end

-- Ordered, de-duplicated effect names (one per Pre/Post pair).
local BASES = {}
local function rebuildBases()
    BASES = {}
    local seen = {}
    for _, effect in ipairs(CATALOGUE) do
        if not seen[effect.base] then
            seen[effect.base] = true
            BASES[#BASES + 1] = effect.base
        end
    end
end

--------------------------------------------------------------------
-- Favourites
--------------------------------------------------------------------

local favourites = {}
local function loadFavourites()
    favourites = {}
    local f = io.open(FAV_FILE, "r")
    if not f then return end
    for line in f:lines() do
        line = trim((line:gsub("\r$", "")))
        if line ~= "" then favourites[line] = true end
    end
    f:close()
end
local function saveFavourites()
    local f = io.open(FAV_FILE, "w")
    if not f then return end
    local names = {}
    for name in pairs(favourites) do names[#names + 1] = name end
    table.sort(names)
    f:write(table.concat(names, "\n"))
    f:close()
end

--------------------------------------------------------------------
-- Resolve helpers
--------------------------------------------------------------------

local function currentTimeline()
    local pm = resolve:GetProjectManager()
    local proj = pm and pm:GetCurrentProject()
    return proj and proj:GetCurrentTimeline(), proj
end

local function findFolder(folder, name)
    if folder:GetName() == name then return folder end
    for _, sub in ipairs(folder:GetSubFolderList()) do
        local hit = findFolder(sub, name)
        if hit then return hit end
    end
end

local function childFolder(folder, name)
    for _, sub in ipairs(folder:GetSubFolderList()) do
        if sub:GetName() == name then return sub end
    end
end

-- Everything the Hub adds to a project lives in ONE top-level bin, "2WIN VFX Hub",
-- with a sub-bin per pack (named after the pack). Hubs before 1.7 made a top-level
-- "2WIN VFX Hub - <pack>" bin per pack; tidyBins moves those inside (folders can't
-- be renamed by script, so they keep their old names there).
local Bins = { HUB = "2WIN VFX Hub", LEGACY = "2WIN VFX Hub - " }

-- presets.drb holds 23.976 media, and some presets start their comp a few frames before the clip.
-- Resolve 21.1.1 re-bases a clip's comp by one hour at the TIMELINE rate whenever it saves the comp
-- in full (Inspector tweak, duplicate, move, reload): a 23.976 clip on a 29.97 (etc.) timeline then
-- freezes the footage under it, and a comp starting before its clip holds its last frames.
-- So the Hub uses a copy of each pack's presets made for the timeline's rate, with every comp starting
-- on the clip's first frame. A pack may ship presets_<fps>.drb; otherwise the Hub builds that copy
-- once from presets.drb (Packs/<pack>/Generated/), with tar (Windows 10+ and macOS have it).
-- Anything failing leaves the Hub exactly as before (presets.drb as is).
Bins.RATES = { "23.976", "24", "25", "29.97", "30", "47.952", "48", "50", "59.94", "60", "119.88", "120" }
Bins.Rate = { VERSION = "r1", failed = {} }

-- Timeline rate -> tag ("29.97"...), or nil when unknown or this pack's copy could not be made.
function Bins.rateTag(tl, pack)
    local ok, v = pcall(function() return tl:GetSetting("timelineFrameRate") end)
    local fps = ok and tonumber(tostring(v or ""):match("[%d%.]+"))
    if not fps then return nil end
    -- carriers are Fusion Compositions, not adjustment clips: one presets.drb at every rate
    for _, e in ipairs(pack and pack.effects or {}) do if e.kind == "carrier" or e.kind == "copy" then return nil end end
    for _, tag in ipairs(Bins.RATES) do
        if math.abs(fps - tonumber(tag)) < 0.01 then
            if pack and Bins.Rate.failed[pack.id .. "@" .. tag] then return nil end
            return tag
        end
    end
    return nil
end

do
    local R = Bins.Rate
    local isWin = package.config:sub(1, 1) == "\\"
    local EXACT = { ["23.976"] = 24000 / 1001, ["29.97"] = 30000 / 1001, ["47.952"] = 48000 / 1001,
                    ["59.94"] = 60000 / 1001, ["119.88"] = 120000 / 1001 }
    -- The two preset records ever shipped zstd-compressed (Lua can't inflate zstd): their plain form.
    local KNOWN = {
        ["00000002000000528128b52ffd205045020014040a270a181a100020f6eeada50d1209466c617368205072653004120f41646a7573746d656e7420436c69701a0909872211b5dcf93740214d621058f11fac40280601001d3002"] =
            "0a270a181a100000000000000000000000000000000020f6eeada50d1209466c617368205072653004120f41646a7573746d656e7420436c69701a0909872211b5dcf93740214d621058f11fac402806",
        ["00000002000000578128b52ffd20556d020064040a2c0a181a100020c888eea90d120e4d563220526970706c65205072653004120f41646a7573746d656e7420436c69701a0909872211b5dcf937402180dc6b2e9c20ac40281401001d3002"] =
            "0a2c0a181a100000000000000000000000000000000020c888eea90d120e4d563220526970706c65205072653004120f41646a7573746d656e7420436c69701a0909872211b5dcf937402180dc6b2e9c20ac402814",
    }

    local function hex2bin(h) return (h:gsub("%x%x", function(c) return string.char(tonumber(c, 16)) end)) end
    local function bin2hex(b) return (b:gsub(".", function(c) return string.format("%02x", c:byte()) end)) end
    local function be32(n) return string.char(math.floor(n / 16777216) % 256, math.floor(n / 65536) % 256, math.floor(n / 256) % 256, n % 256) end

    -- IEEE-754 little-endian doubles (positive, normal numbers are all this needs)
    local function packDouble(x)
        local m, e = math.frexp(x)
        local mant = (m * 2 - 1) * 2 ^ 52
        local exp = e - 1 + 1023
        local b = {}
        for i = 1, 6 do b[i] = mant % 256; mant = math.floor(mant / 256) end
        b[7] = (exp % 16) * 16 + mant
        b[8] = math.floor(exp / 16)
        return string.char(unpack(b))
    end
    R.packDouble = packDouble

    -- protobuf: list of { field, wire, value } (varints as numbers, the rest as byte strings)
    local function varint(s, i)
        local n, mul = 0, 1
        while true do
            local c = s:byte(i); i = i + 1
            n = n + (c % 128) * mul; mul = mul * 128
            if c < 128 then return n, i end
        end
    end
    local function encVarint(n)
        local out = {}
        repeat
            local c = n % 128; n = math.floor(n / 128)
            out[#out + 1] = string.char(n > 0 and c + 128 or c)
        until n == 0
        return table.concat(out)
    end
    local function pbParse(s)
        local out, i = {}, 1
        while i <= #s do
            local key; key, i = varint(s, i)
            local f, w = math.floor(key / 8), key % 8
            local v
            if w == 0 then v, i = varint(s, i)
            elseif w == 1 then v = s:sub(i, i + 7); i = i + 8
            elseif w == 5 then v = s:sub(i, i + 3); i = i + 4
            elseif w == 2 then local n; n, i = varint(s, i); v = s:sub(i, i + n - 1); i = i + n
            else error("wire " .. w) end
            out[#out + 1] = { f, w, v }
        end
        return out
    end
    local function pbBuild(list)
        local out = {}
        for _, x in ipairs(list) do
            local f, w, v = x[1], x[2], x[3]
            out[#out + 1] = encVarint(f * 8 + w)
            if w == 0 then out[#out + 1] = encVarint(v)
            elseif w == 2 then out[#out + 1] = encVarint(#v) .. v
            else out[#out + 1] = v end
        end
        return table.concat(out)
    end

    -- One preset's generator record (hex) -> the same record at `rate`, starting at `start` seconds.
    local function newGenerator(hex, rate, start)
        local b = hex2bin(hex)
        local flag = b:byte(9)
        local raw
        if flag == 0x80 then raw = b:sub(10)
        elseif flag == 0x81 and KNOWN[hex:lower()] then raw = hex2bin(KNOWN[hex:lower()])
        else return nil end
        local fields = pbParse(raw)
        local seen3, seen4 = false, false
        for _, x in ipairs(fields) do
            if x[1] == 3 then x[3] = pbBuild({ { 1, 1, packDouble(rate) } }); seen3 = true end
            if x[1] == 4 and x[2] == 1 then x[3] = packDouble(start); seen4 = true end
        end
        if not (seen3 and seen4) then return nil end      -- not an adjustment-clip preset (titles...)
        raw = pbBuild(fields)
        local out = b:sub(1, 4) .. be32(#raw + 1) .. string.char(0x80) .. raw
        local h = bin2hex(out)
        return hex:match("%u") and h:upper() or h
    end

    -- The comp record: FusionStartFrameOffset (a 4-byte int in Resolve's QVariantMap) -> value.
    local OFFKEY = bin2hex(("FusionStartFrameOffset"):gsub(".", "\0%0"))
    local function newComp(hex, value)
        local lower = hex:lower()
        local k = lower:find(OFFKEY, 1, true)
        if not k then return nil end
        local p = k + #OFFKEY                            -- type (4 bytes), null flag (1), value (4)
        local typ = lower:sub(p, p + 7)
        if typ ~= "00000002" and typ ~= "00000003" then return nil end
        if value < 0 then value = value + 4294967296 end
        local v = bin2hex(be32(value))
        if hex:match("%u") then v = v:upper() end
        return hex:sub(1, p + 9) .. v .. hex:sub(p + 18)
    end

    -- Rewrites one MpFolder.xml; returns new text and the number of presets changed (nil on error).
    function R.rewriteXml(text, tag)
        local rate = EXACT[tag] or tonumber(tag)
        local base = math.floor(3600 * rate + 1e-6)          -- what Resolve uses: 86313 at 23.976, 107892 at 29.97
        local start = (base + 0.25) / rate                   -- +0.25 frame: In lands on base whether Resolve floors or rounds
        local out, pos, changed = {}, 1, 0
        while true do
            local g = text:find("<Sm2MpGenerator ", pos, true)
            if not g then break end
            local nextG = text:find("<Sm2MpGenerator ", g + 1, true) or (#text + 1)
            local a1 = text:find("<FieldsBlob>", g, true)
            local a2 = a1 and text:find("</FieldsBlob>", a1, true)
            local c0 = a2 and text:find("<Sm2TiCompositionTable", a2, true)
            local c1 = c0 and text:find("<FieldsBlob>", c0, true)
            local c2 = c1 and text:find("</FieldsBlob>", c1, true)
            if not (a2 and c2) or c2 > nextG then
                out[#out + 1] = text:sub(pos, nextG - 1); pos = nextG
            else
                local gen = newGenerator(text:sub(a1 + 12, a2 - 1), rate, start)
                local comp = gen and newComp(text:sub(c1 + 12, c2 - 1), -base)
                if gen and comp then
                    out[#out + 1] = text:sub(pos, a1 + 11) .. gen .. text:sub(a2, c1 + 11) .. comp
                    pos = c2; changed = changed + 1
                else
                    out[#out + 1] = text:sub(pos, nextG - 1); pos = nextG
                end
            end
        end
        out[#out + 1] = text:sub(pos)
        return table.concat(out), changed
    end

    -- Runs a command and waits for it; on Windows without a console window.
    local function run(cmd)
        if not isWin then
            local r = os.execute(cmd .. " >/dev/null 2>&1")
            return r == 0 or r == true
        end
        local ok, res = pcall(function()
            local ffi = require("ffi")
            pcall(ffi.cdef, [[
                int __stdcall CreateProcessW(const uint16_t*, uint16_t*, void*, void*, int, unsigned long, void*, const uint16_t*, void*, void*);
                unsigned long __stdcall WaitForSingleObject(void*, unsigned long);
                int __stdcall GetExitCodeProcess(void*, unsigned long*);
                int __stdcall CloseHandle(void*);
            ]])
            pcall(ffi.cdef, [[ int __stdcall MultiByteToWideChar(unsigned int, unsigned long, const char*, int, uint16_t*, int); ]])
            local k = ffi.load("kernel32")
            local n = k.MultiByteToWideChar(65001, 0, cmd, -1, nil, 0)
            local w = ffi.new("uint16_t[?]", n); k.MultiByteToWideChar(65001, 0, cmd, -1, w, n)
            local si = ffi.new("uint8_t[104]"); ffi.cast("uint32_t*", si)[0] = 104
            local pi = ffi.new("void*[3]")
            if k.CreateProcessW(nil, w, nil, nil, 0, 0x08000000, nil, nil, si, pi) == 0 then return false end
            k.WaitForSingleObject(pi[0], 120000)
            local code = ffi.new("unsigned long[1]"); k.GetExitCodeProcess(pi[0], code)
            k.CloseHandle(pi[0]); k.CloseHandle(pi[1])
            return code[0] == 0
        end)
        return ok and res
    end
    -- Windows: double quotes, backslashes. macOS: single quotes (safe for spaces, [ ], $ and quotes).
    local function q(p)
        if isWin then return '"' .. p:gsub("/", "\\") .. '"' end
        return "'" .. p:gsub("'", "'\\''") .. "'"
    end
    local TAR = isWin and (os.getenv("SystemRoot") or "C:\\Windows") .. "\\System32\\tar.exe" or "tar"
    local function mkdir(p)
        if isWin then return run('cmd.exe /c mkdir ' .. q(p)) or fileExists(p .. "/.") end
        return run("mkdir -p " .. q(p))
    end
    local function rmtree(p)
        if isWin then run('cmd.exe /c rmdir /s /q ' .. q(p)) else run("rm -rf " .. q(p)) end
    end

    -- Builds Packs/<pack>/Generated/presets_<tag>_<stamp>_r1.drb from presets.drb. Returns its path or nil.
    local function build(pack, tag, out)
        local gen = pack.dir .. "/Generated"
        local tmp = gen .. "/tmp_" .. tag:gsub("%.", "_")
        local log = { os.date("%Y-%m-%d %H:%M:%S") .. "  " .. pack.id .. " @" .. tag .. "  tar=" .. TAR }
        local function note(s) log[#log + 1] = s; writeAll(gen .. "/build_log_" .. tag .. ".txt", table.concat(log, "\n") .. "\n") end
        rmtree(tmp); mkdir(tmp)
        local okX = run(q(TAR) .. " -xf " .. q(pack.drbPath) .. " -C " .. q(tmp))
        note("extract " .. tostring(okX))
        if not okX then rmtree(tmp); return nil end
        local list = tmp .. "/.files"
        -- the bin's folder XMLs: listed by tar itself (no directory walking in plain Lua)
        local okList
        if isWin then
            -- /s + one outer pair of quotes: cmd keeps the inner quoted paths intact
            okList = run('cmd.exe /s /c "' .. q(TAR) .. ' -tf ' .. q(pack.drbPath) .. ' > ' .. q(list) .. '"')
        else   -- not run(): its own >/dev/null would swallow the listing
            local r = os.execute(q(TAR) .. " -tf " .. q(pack.drbPath) .. " > " .. q(list) .. " 2>/dev/null")
            okList = (r == 0 or r == true)
        end
        local names = okList and readAll(list)
        os.remove(list)
        note("list " .. tostring(okList) .. " entries " .. (names and select(2, names:gsub("\n", "")) or 0))
        if not names then rmtree(tmp); return nil end
        local total, tops = 0, {}
        for name in names:gmatch("[^\r\n]+") do
            local top = name:match("^([^/]+)")
            if top and not tops[top] then tops[top] = true; tops[#tops + 1] = top end
            if name:match("MpFolder%.xml$") then
                local path = tmp .. "/" .. name
                local text = readAll(path)
                if not text then rmtree(tmp); return nil end
                local new, n = R.rewriteXml(text, tag)
                if not new or not writeAll(path, new) then rmtree(tmp); return nil end
                total = total + n
            end
        end
        note("presets rewritten " .. total)
        if total == 0 then rmtree(tmp); return nil end
        os.remove(out)
        local args = {}
        for _, t in ipairs(tops) do args[#args + 1] = q(t) end
        local ok = run(q(TAR) .. " --format zip -cf " .. q(out) .. " -C " .. q(tmp) .. " " .. table.concat(args, " "))
        rmtree(tmp)
        note("zip " .. tostring(ok) .. " exists " .. tostring(fileExists(out)))
        if not ok or not fileExists(out) then os.remove(out); return nil end
        return out, total
    end

    -- The presets file for this pack at this rate: shipped presets_<tag>.drb, or the built copy.
    function R.path(pack, tag)
        if not tag then return nil end
        local key = pack.id .. "@" .. tag
        if R.failed[key] then return nil end
        for _, e in ipairs(pack.effects or {}) do          -- titles / overlays: not adjustment-clip presets
            if e.place then R.failed[key] = true; return nil end
        end
        local mark = pack.dir .. "/Generated/failed_" .. tag .. "_" .. (pack.presets or "x") .. "_" .. R.VERSION .. ".txt"
        if fileExists(mark) then R.failed[key] = true; return nil end
        local shipped = pack.dir .. "/presets_" .. tag .. ".drb"
        if fileExists(shipped) then return shipped end
        if not fileExists(pack.drbPath) then R.failed[key] = true; return nil end
        local out = pack.dir .. "/Generated/presets_" .. tag .. "_" .. (pack.presets or "x") .. "_" .. R.VERSION .. ".drb"
        if fileExists(out) then return out end
        mkdir(pack.dir .. "/Generated")
        local ok, res = pcall(build, pack, tag, out)
        if ok and res then return res end
        R.failed[key] = true
        writeAll(mark, tostring(res))                       -- don't retry every session (a new VERSION retries)
        return nil
    end
end

function Bins.hub(mp, create)
    local root = mp:GetRootFolder()
    local f = childFolder(root, Bins.HUB)
    if not f and create then f = mp:AddSubFolder(root, Bins.HUB) end
    return f
end

-- Every folder that may hold this pack's presets: its sub-bin in the Hub bin, a tidied
-- legacy bin, or a legacy bin still loose in the media pool.
function Bins.folders(mp, pack)
    local out, hub = {}, Bins.hub(mp, false)
    if hub then
        out[#out + 1] = childFolder(hub, pack.name)
        out[#out + 1] = pack.bin ~= pack.name and childFolder(hub, pack.bin) or nil
        for _, old in ipairs(pack.oldNames or {}) do        -- bins made under an earlier pack name
            out[#out + 1] = childFolder(hub, old)
            out[#out + 1] = childFolder(hub, "2WIN VFX Hub - " .. old)
        end
    end
    if #out == 0 then out[#out + 1] = findFolder(mp:GetRootFolder(), pack.bin) end
    return out
end

function Bins.pack(mp, pack, create)
    local f = Bins.folders(mp, pack)[1]
    if not f and create then
        local hub = Bins.hub(mp, true)
        f = hub and mp:AddSubFolder(hub, pack.name)
    end
    return f
end

function Bins.tidy(proj)
    local mp = proj:GetMediaPool()
    local loose = {}
    for _, sub in ipairs(mp:GetRootFolder():GetSubFolderList()) do
        if sub:GetName():sub(1, #Bins.LEGACY) == Bins.LEGACY then loose[#loose + 1] = sub end
    end
    if #loose == 0 then return 0 end
    local hub = Bins.hub(mp, true)
    return (hub and mp:MoveFolders(loose, hub)) and #loose or 0
end

-- A pack whose pack.txt carries "presets = <stamp>" is imported into its own
-- sub-bin per stamp, so an updated presets.drb comes in fresh; older sub-bins stay
-- put for clips already on timelines.
-- With a rate tag (see Bins.rateTag) that rate's copy gets its own sub-bin: "Presets <stamp> @29.97fps".
local function stampFolderName(pack, tag)
    local name = (pack.presets and pack.presets ~= "") and ("Presets " .. pack.presets) or nil
    if tag then name = (name or "Presets") .. " @" .. tag .. "fps " .. Bins.Rate.VERSION end
    return name
end

-- Every clip under each pack's bin, by lower-cased name. Pack bins are indexed
-- first, in pack order (the current stamp's sub-bin ahead of older ones), so they
-- win over loose duplicates elsewhere.
local presetIndex = {}
local stalePacks = {}      -- pack ids whose bin is in the project but not their current presets
                          -- (by id: RESCAN / startup re-read PACKS, effects keep older tables)

local function refreshPresets()
    presetIndex, stalePacks = {}, {}
    local tl, proj = currentTimeline()
    if not proj then return presetIndex end
    local root = proj:GetMediaPool():GetRootFolder()
    local function collect(folder, generatorsOnly)
        for _, clip in ipairs(folder:GetClipList()) do
            if not generatorsOnly or clip:GetClipProperty("Type") == "Generator" then
                -- Names in the wild carry stray trailing spaces ("Flash Post ").
                local key = trim(clip:GetName()):lower()
                if not presetIndex[key] then presetIndex[key] = clip end
            end
        end
        for _, sub in ipairs(folder:GetSubFolderList()) do collect(sub, generatorsOnly) end
    end
    local mp = proj:GetMediaPool()
    for _, pack in ipairs(PACKS) do
        local folders = Bins.folders(mp, pack)
        local stamp = stampFolderName(pack, tl and Bins.rateTag(tl, pack))
        local current
        for _, f in ipairs(folders) do current = current or (stamp and childFolder(f, stamp)) end
        if current then collect(current, false) end
        for _, f in ipairs(folders) do collect(f, false) end
        -- No bin of the current stamp (and rate) yet: import it, even when same-named presets sit
        -- elsewhere in the pool (an old Power Bin import), so the fixed presets are always used.
        if stamp and not current then stalePacks[pack.id] = true end
    end
    collect(root, true)
    return presetIndex
end

-- Imports a pack's presets into its sub-bin of the Hub bin, only when they're missing or
-- out of date. Called with the pack of the effect being placed (1.7+: nothing is imported
-- just by opening the Hub). Idempotent.
local function importPacks(proj, only)
    local mp = proj:GetMediaPool()
    local root, previous = mp:GetRootFolder(), mp:GetCurrentFolder()
    local messages, imported = {}, false
    for _, pack in ipairs(PACKS) do
      if not only or pack.id == only.id then
        local needed = {}
        for _, e in ipairs(pack.effects) do
            if e.kind == "preset" or e.kind == "carrier" or e.kind == "copy" then needed[#needed + 1] = e.name:lower() end
        end
        if #needed > 0 then
            local existing = Bins.pack(mp, pack, false)
            local tl = proj:GetCurrentTimeline()
            local tag = tl and Bins.rateTag(tl, pack)
            local drbPath = tag and Bins.Rate.path(pack, tag)
            if not drbPath then tag, drbPath = nil, pack.drbPath end   -- could not be made: presets.drb as before
            local stamp = stampFolderName(pack, tag)
            local target = existing
            if existing and stamp then target = childFolder(existing, stamp) end
            local have = {}
            if target then
                local function walk(f)
                    for _, clip in ipairs(f:GetClipList()) do have[trim(clip:GetName()):lower()] = true end
                    for _, sub in ipairs(f:GetSubFolderList()) do walk(sub) end
                end
                walk(target)
            end
            local complete = true
            for _, n in ipairs(needed) do if not have[n] then complete = false end end
            if not complete then
                if not fileExists(drbPath) then
                    messages[#messages + 1] = pack.name .. ": presets file missing, reinstall the pack"
                else
                    local dest = existing or Bins.pack(mp, pack, true)
                    if dest and stamp then dest = target or mp:AddSubFolder(dest, stamp) end
                    if dest and mp:SetCurrentFolder(dest) and mp:ImportFolderFromFile(drbPath) then
                        imported = true
                        messages[#messages + 1] = pack.name .. " ready"
                    else
                        messages[#messages + 1] = pack.name .. ": import failed"
                    end
                end
            end
        end
      end
    end
    if previous then mp:SetCurrentFolder(previous) end
    return imported, #messages > 0 and table.concat(messages, " | ") or "All packs ready"
end

--------------------------------------------------------------------
-- Grouping
--------------------------------------------------------------------

-- Dense list on purpose: ipairs over { only, pre, post } stops at the first nil.
local function variantsOf(group)
    local out = {}
    if group.pre  then out[#out + 1] = group.pre  end
    if group.post then out[#out + 1] = group.post end
    if group.only then out[#out + 1] = group.only end
    return out
end

local GROUPS = {}

local function buildGroups()
    local byBase, order = {}, {}
    for _, effect in ipairs(CATALOGUE) do
        -- a carrier's Pre / Post (Random Edits Pre / Post) is its own entry, apart from the plain carrier
        local key = effect.base
        if effect.carrier and effect.cat ~= "ONLY" then key = effect.base .. " Pre/Post" end
        local g = byBase[key]
        if not g then
            g = { base = key, type = effect.category }
            byBase[key] = g
            order[#order + 1] = g
        end
        if     effect.cat == "PRE"  then g.pre  = effect
        elseif effect.cat == "POST" then g.post = effect
        else                             g.only = effect end
    end
    for _, g in ipairs(order) do
        local any = g.only or g.post or g.pre
        g.animation = loadAnimation(any.pack.dir .. "/Animations/_Groups/" .. g.base) or any.animation
        g.thumb   = any.thumb
        g.preview = any.preview
        g.pack    = any.pack
    end
    local rank = {}
    for i, c in ipairs(CATEGORIES) do rank[c] = i end
    local pos = {}
    for _, pack in ipairs(PACKS) do
        for n, v in pairs(pack.pos or {}) do if not pos[n] or v < pos[n] then pos[n] = v end end
    end
    table.sort(order, function(a, b)
        local ra, rb = rank[a.type] or 999, rank[b.type] or 999
        if ra ~= rb then return ra < rb end
        local pa, pb = pos[a.base:lower()] or 999, pos[b.base:lower()] or 999
        if pa ~= pb then return pa < pb end
        return displayName(a.base):lower() < displayName(b.base):lower()
    end)
    GROUPS = order
end

--------------------------------------------------------------------
-- Placing an effect
--------------------------------------------------------------------

-- endFrame is counted in the preset's OWN frame rate, and Resolve conforms
-- the result to the timeline's. Nothing reports that ratio, so the real
-- timeline length is measured on first use and remembered here.
local trueLength = {}

-- A Post on a short clip is trimmed to the clip, but never below this many
-- frames: shakes, distortions etc. squeezed any shorter look rushed.
local POST_MIN = 6
-- FIT TO CLIP (lyrics) never makes a text animation shorter than this.
local FIT_MIN = 12

local function place(mp, item, trackIndex, at, length, startFrame)
    local added = mp:AppendToTimeline({ {
        mediaPoolItem = item,
        startFrame    = startFrame or 0,
        endFrame      = (startFrame or 0) + length,
        trackIndex    = trackIndex,
        recordFrame   = at,
        mediaType     = 1,
    } })
    return added and added[1]
end

-- A generator placed by script is named "Adjustment Clip" on the timeline; give
-- it the preset's name (pcall: TimelineItem:SetName is missing in older Resolve).
local function nameClip(item, name)
    if item then pcall(function() item:SetName(name) end) end
end

-- The playhead as a timeline frame number (the same numbering as GetStart).
local function playheadFrame(tl)
    local tc = tl:GetCurrentTimecode() or ""
    local h, m, s, f = tc:match("^(%d+)[:;](%d+)[:;](%d+)[:;.](%d+)$")
    if not h then return nil end
    local base = math.floor((tonumber(tl:GetSetting("timelineFrameRate")) or 24) + 0.5)
    local minutes = tonumber(h) * 60 + tonumber(m)
    local frames = (minutes * 60 + tonumber(s)) * base + tonumber(f)
    if tc:find(";") then   -- drop-frame timecode skips frame numbers every minute but each tenth
        frames = frames - math.floor(base / 15) * (minutes - math.floor(minutes / 10))
    end
    return frames
end

-- The selected clip, plus the track it sits on.
local function findTarget(tl, preferPlayhead)
    -- Footage resolves to a media pool item; an effect clip on the timeline
    -- never does, which makes this the dependable "is it our clip" test.
    local function isGenerator(item)
        return item ~= nil and item:GetMediaPoolItem() == nil
    end
    -- Each Resolve call costs ~0.5 ms, so never walk a whole track: a track's items are in
    -- timeline order and never overlap, so binary-search the last item starting at or
    -- before the frame (about ten calls however long the timeline is).
    local function lastStartingBy(list, frame)
        local lo, hi, found = 1, #list, nil
        while lo <= hi do
            local mid = math.floor((lo + hi) / 2)
            if math.floor(list[mid]:GetStart()) <= frame then found = list[mid]; lo = mid + 1
            else hi = mid - 1 end
        end
        return found
    end

    -- Highlighted FOOTAGE is the target. Highlighted effect clips are ignored (they are
    -- usually just left selected from before): with no footage highlighted, the clip
    -- under the playhead is used. (1.7.2: they used to be mapped to the footage under
    -- each one, so a highlighted Pre + Post pair placed the effect on two shots.)
    local picks = {}
    -- ipairs, not pairs: Resolve's Lua lists carry an extra "__flags" key.
    -- Timeline.GetSelectedClips only exists from Resolve 21.0.4: on older versions (20.x, 19) the
    -- call itself errors ("attempt to call method 'GetSelectedClips' (a nil value)"), so it is
    -- guarded and those versions fall through to the clip under the playhead below.
    local okSel, sel = pcall(function() return tl:GetSelectedClips() end)
    if okSel and sel then for _, c in ipairs(sel) do if not isGenerator(c) then picks[#picks + 1] = c end end end
    -- Resolve auto-selects one half of a fresh split, usually the LEFT piece, whose head is
    -- the PREVIOUS cut. For transitions and overlays the playhead decides: a single selected
    -- clip that does not contain the playhead, while the playhead sits on a cut, is that
    -- leftover selection and is dropped. (Clip effects always follow the selection.)
    if preferPlayhead and #picks == 1 then
        local frame = playheadFrame(tl)
        if frame and not (picks[1]:GetStart() <= frame and frame < picks[1]:GetEnd()) then
            local onCut = false
            for tr = 1, tl:GetTrackCount("video") do
                local item = lastStartingBy(tl:GetItemListInTrack("video", tr) or {}, frame)
                if item and math.floor(item:GetStart()) == frame and not isGenerator(item) then onCut = true end
            end
            if onCut then picks = {} end
        end
    end
    if #picks == 0 then
        -- Not GetCurrentVideoItem: after a cut or playhead move it keeps naming the previous
        -- clip for ~0.7 s. The timecode and the track lists are current, so use those.
        local frame, cur = playheadFrame(tl), nil
        if frame then
            for tr = 1, tl:GetTrackCount("video") do
                local item = lastStartingBy(tl:GetItemListInTrack("video", tr) or {}, frame)
                if item and frame < item:GetEnd() then cur = item end   -- the highest track wins
            end
        else
            cur = tl:GetCurrentVideoItem()
        end
        if cur then picks = { cur } end
    end
    if #picks == 0 then return nil, "Select a clip on the timeline first." end

    -- A second apply would otherwise target the effect clip just placed.
    local base = {}
    for _, clip in ipairs(picks) do
        if isGenerator(clip) then
            local s, e = math.floor(clip:GetStart()), math.floor(clip:GetEnd())
            local under
            for tr = 1, tl:GetTrackCount("video") do
                if under then break end
                local item = lastStartingBy(tl:GetItemListInTrack("video", tr) or {}, s)
                if item and not isGenerator(item) and item:GetEnd() >= e then under = item end
            end
            clip = under or clip
        end
        base[#base + 1] = clip
    end

    -- GetSelectedClips also returns the LINKED AUDIO of highlighted clips (same name, same start): each one is
    -- mapped to its video clip, and every video clip counts once - otherwise a cut with audio got 2 targets
    -- (BOTH = 4 effect clips).
    local out, seen = {}, {}
    for _, clip in ipairs(base) do
        local id, nm = clip:GetUniqueId(), clip:GetName()
        local s, e = math.floor(clip:GetStart()), math.floor(clip:GetEnd())
        local track, vid, byName, byNameTrack
        for tr = 1, tl:GetTrackCount("video") do
            for _, item in ipairs(tl:GetItemListInTrack("video", tr)) do
                -- the same clip always has the same start, so the cheap test goes first
                if math.floor(item:GetStart()) == s then
                    if item:GetUniqueId() == id then
                        track, vid = track or tr, vid or item
                    elseif item:GetName() == nm and not isGenerator(item) and not byName then
                        byName, byNameTrack = item, tr
                    end
                end
            end
        end
        if not vid and byName then vid, track = byName, byNameTrack end
        local key = vid and vid:GetUniqueId()
        if vid and not seen[key] then
            seen[key] = true
            out[#out + 1] = { item = vid, track = track, s = s, e = math.floor(vid:GetEnd()) }
        end
    end
    if #out == 0 then return nil, "Could not locate the selected clip's track." end
    return out
end

-- Lowest track above the clip that is clear across the span.
local function destinationTrack(tl, fromTrack, s, e)
    for tr = fromTrack + 1, tl:GetTrackCount("video") do
        local clear = true
        for _, item in ipairs(tl:GetItemListInTrack("video", tr)) do
            if item:GetStart() < e and item:GetEnd() > s then clear = false break end
        end
        if clear then return tr end
    end
    if not tl:AddTrack("video") then return nil end
    return tl:GetTrackCount("video")
end

-- Clip-level effects: duplicate the shot, effect on the copy. A multicam
-- re-appended from the pool lands on Angle 1, so the timeline is duplicated
-- in the background, the twin of the shot flattened there, and its media +
-- left offset used; the temp timeline is then deleted.
local function angleSource(tl, proj, shot, track)
    local mp = proj:GetMediaPool()
    local twin = tl:DuplicateTimeline("2WIN VFX Hub Flatten (temp)")
    if not twin then return nil, nil, "could not duplicate the timeline to flatten" end
    local s = math.floor(shot:GetStart())
    local media, left, err
    local oldResolve = false
    for _, item in ipairs(twin:GetItemListInTrack("video", track)) do
        if math.floor(item:GetStart()) == s then
            -- TimelineItem.FlattenMulticam is new in Resolve 21.1: guarded so an older Resolve fails with
            -- a clear message and the temp timeline below is still cleaned up.
            local okF, flatRes = pcall(function() return item:FlattenMulticam(resolve.FLATTEN_MULTICAM_RETAIN_GRADE_FROM_ANGLE) end)
            if not okF then oldResolve = true end
            if okF and flatRes then
                for _, flat in ipairs(twin:GetItemListInTrack("video", track)) do
                    if math.floor(flat:GetStart()) == s then
                        media, left = flat:GetMediaPoolItem(), flat:GetLeftOffset()
                    end
                end
            end
        end
    end
    if not media then
        err = oldResolve and "Effects on multicam clips need DaVinci Resolve 21.1 or newer - please update Resolve."
            or "could not flatten the multicam angle"
    end
    proj:SetCurrentTimeline(tl)
    mp:DeleteTimelines({ twin })
    return media, left, err
end

--------------------------------------------------------------------
-- UNDO journal: what the last placement created, so one button can take it back.
-- Entries: { label, clips = {UniqueId...}, comps = {{id=UniqueId, name=compName}...} }
-- Only things the Hub itself created are ever removed; the customer's own clips are never touched.
--------------------------------------------------------------------
Bins.J = { current = nil, last = nil, stack = {} }
function Bins.J.begin(label)
    Bins.J.current = { label = label, clips = {}, comps = {} }
end
function Bins.J.finish()
    local e = Bins.J.current
    Bins.J.current = nil
    if e and (#e.clips > 0 or #e.comps > 0) then
        Bins.J.stack[#Bins.J.stack + 1] = e
        if #Bins.J.stack > 20 then table.remove(Bins.J.stack, 1) end
    end
end
function Bins.J.entry(label)
    if not Bins.J.current then Bins.J.begin(label) end
    return Bins.J.current
end
function Bins.J.addClip(item, label)
    local ok, id = pcall(function() return item:GetUniqueId() end)
    if ok and id then local e = Bins.J.entry(label); e.clips[#e.clips + 1] = id end
end
function Bins.J.addComp(item, name, label)
    local ok, id = pcall(function() return item:GetUniqueId() end)
    if ok and id then local e = Bins.J.entry(label); e.comps[#e.comps + 1] = { id = id, name = name } end
end
function Bins.J.count() return #Bins.J.stack end
-- a clip an effect switched off (Bins.copyFx: the original under the MV Motion Blur clip) - UNDO switches it on
function Bins.J.addEnable(item, label)
    local ok, id = pcall(function() return item:GetUniqueId() end)
    if ok and id then local e = Bins.J.entry(label); e.enables = e.enables or {}; e.enables[#e.enables + 1] = id end
end

-- Removes the newest journal entry. Returns a status line.
function Bins.J.undo(tl)
    local e = Bins.J.stack[#Bins.J.stack]
    if not e then return "nothing to undo" end
    if not tl then return "No timeline is open." end
    local byId = {}
    for tr = 1, tl:GetTrackCount("video") do
        for _, item in ipairs(tl:GetItemListInTrack("video", tr) or {}) do
            local ok, id = pcall(function() return item:GetUniqueId() end)
            if ok and id then byId[id] = item end
        end
    end
    local doomed, gone, restored = {}, 0, 0
    for _, id in ipairs(e.clips) do
        if byId[id] then doomed[#doomed + 1] = byId[id] else gone = gone + 1 end
    end
    for _, c in ipairs(e.comps) do
        local item = byId[c.id]
        local done = item and item:DeleteFusionCompByName(c.name)
        if item and not done then
            -- Resolve will not delete a clip's only comp: take the effect out of it and
            -- wire the clip straight through, so it renders exactly as before.
            local comp = item:GetFusionCompByName(c.name)
            if comp then
                local mi, mo
                for _, tool in pairs(comp:GetToolList(false)) do
                    if type(tool) ~= "number" then
                        if tool.ID == "MediaIn" then mi = mi or tool
                        elseif tool.ID == "MediaOut" then mo = mo or tool
                        else tool:Delete() end
                    end
                end
                if mi and mo then mo:ConnectInput("Input", mi) end
                done = true
            end
        end
        if done then restored = restored + 1 else gone = gone + 1 end
    end
    if #doomed > 0 then tl:DeleteClips(doomed, false) end
    for _, id in ipairs(e.enables or {}) do
        if byId[id] then pcall(function() byId[id]:SetClipEnabled(true) end) end
    end
    table.remove(Bins.J.stack)
    local msg = "undid " .. (e.label or "last effect")
    if gone > 0 then msg = msg .. "  (" .. gone .. " already removed)" end
    return msg
end

-- Carrier effects (Random Edits): a retime effect has to reach frames outside the shot, but an
-- adjustment clip has just the frame under it, and an Edit-page effect on a Fusion clip only
-- reaches that clip's own frames. So the preset is a media-pool Fusion Generator holding the
-- effect's macro (its controls show in the Inspector). Each placement feeds it two nested sources:
--   1. the shot's WHOLE file as a compound clip carrying the shot's grade (Bins.reSource), so every
--      pulled frame looks like the shot (an Edit-page effect gets its clip's grade after it);
--   2. a snapshot of the edit itself (Bins.reSnapshot), for Pick From = Whole Timeline.
-- The macro's hidden SourceFirst/SourceLast/SourceShift and TLFirst/TLLast/TLShift say where each
-- sits in comp time. The shot itself is never touched.

-- A sub-bin of the pack's bin for media the Hub makes (graded sources, timeline snapshots).
function Bins.packSub(mp, pack, name)
    local f = pack and Bins.pack(mp, pack, true)
    return f and (childFolder(f, name) or mp:AddSubFolder(f, name))
end

-- The shot's whole file (a multicam shot: its angle's file) as a compound clip with the shot's
-- grade, built past the timeline's end and taken off again. Returns the compound, the frame of it
-- under the shot's head and its length (timeline frames), or nil and why.
function Bins.reSource(tl, proj, shot, track, pack)
    local mp = proj:GetMediaPool()
    local mpi, left = shot:GetMediaPoolItem(), shot:GetLeftOffset()
    if not mpi then return nil, "select a video clip (not an effect clip)" end
    if mpi:GetClipProperty("Type") == "Multicam" then
        local why
        mpi, left, why = angleSource(tl, proj, shot, track)
        if not mpi then return nil, why end
    end
    local frames = tonumber(mpi:GetClipProperty("Frames")) or 0
    if frames < 1 then return nil, "the clip's media has no frames" end
    local temp = place(mp, mpi, 1, math.floor(tl:GetEndFrame()) + 10, frames, 0)
    if not temp then return nil, "could not lay out the clip's media" end
    shot:CopyGrades({ temp })
    local cc = tl:CreateCompoundClip({ temp }, { name = "Random Edits source - " .. mpi:GetName() })
    if not cc then
        tl:DeleteClips({ temp }, false)
        return nil, "could not make the graded source"
    end
    local cmpi = cc:GetMediaPoolItem()
    local length = math.floor(cc:GetEnd()) - math.floor(cc:GetStart())
    tl:DeleteClips({ cc }, false)
    if not cmpi then return nil, "could not make the graded source" end
    local bin = Bins.packSub(mp, pack, "Graded sources")
    if bin then mp:MoveClips({ cmpi }, bin) end
    return cmpi, left, length
end

-- Whole Timeline: the edit as it is now (minus Random Edits carriers, so a carrier never feeds on
-- itself) as ONE compound clip - grades, titles and adjustment clips included. A Timeline-type
-- MediaIn comes in as layers whose video has no alpha (only titles showed through the macro); a
-- Compound one is a flat picture. Made on a duplicate of the timeline, which is deleted again.
-- Only the stretch of the timeline around the shot: clips joined across gaps under 10 seconds, so
-- strays parked far down the timeline (seen: clips 38 minutes past the end of a music video) don't
-- turn most Whole Timeline picks into empty frames. One per stretch per Hub session (reopen the Hub
-- after a re-edit for a fresh one).
function Bins.reStretch(tl, at)
    local spans = {}
    for tr = 1, tl:GetTrackCount("video") do
        for _, it in ipairs(tl:GetItemListInTrack("video", tr) or {}) do
            spans[#spans + 1] = { math.floor(it:GetStart()), math.floor(it:GetEnd()) }
        end
    end
    table.sort(spans, function(a, b) return a[1] < b[1] end)
    local gap = math.floor(10 * (tonumber(tl:GetSetting("timelineFrameRate")) or 24))
    local lo, hi
    for _, sp in ipairs(spans) do
        if lo and sp[1] - hi > gap then
            if at < hi then return lo, hi end
            lo, hi = nil, nil
        end
        if not lo then lo, hi = sp[1], sp[2] else hi = math.max(hi, sp[2]) end
    end
    return lo, hi
end

Bins.reSnaps = {}
-- every Random Edits carrier name (plain, Pre, Post): none of them may feed a snapshot
Bins.reNames = { ["Random Edits"] = true, ["Random Edits Pre"] = true, ["Random Edits Post"] = true }
function Bins.reSnapshot(tl, proj, pack, at)
    local lo, hi = Bins.reStretch(tl, at)
    if not lo then return nil end
    local key = tl:GetUniqueId() .. "@" .. lo
    local hit = Bins.reSnaps[key]
    if hit then return hit[1], hit[2], hit[3] end
    local mp = proj:GetMediaPool()
    local snap = tl:DuplicateTimeline(tl:GetName() .. " (Random Edits temp)")
    if not snap then return nil end
    proj:SetCurrentTimeline(snap)
    local items, first = {}, nil   -- first: the timeline frame the compound starts at (its earliest clip)
    for tr = 1, snap:GetTrackCount("video") do
        local drop = {}
        for _, it in ipairs(snap:GetItemListInTrack("video", tr) or {}) do
            -- Carriers are told apart WITHOUT opening comps: loading some Fusion titles' comps by
            -- script crashes Resolve 21.1.1 (fusionsystem.dll/lua5.1.dll, seen with MV Titles in a
            -- duplicated timeline). A carrier is a generator (no media pool item) named after its preset.
            local nm = trim(it:GetName() or "")
            local carrier = it:GetMediaPoolItem() == nil and (nm == Bins.reName or Bins.reNames[nm])
            local s, e = math.floor(it:GetStart()), math.floor(it:GetEnd())
            if carrier then drop[#drop + 1] = it
            elseif s >= lo and e <= hi then
                items[#items + 1] = it
                if not first or s < first then first = s end
            end
        end
        if #drop > 0 then snap:DeleteClips(drop, false) end
    end
    local cc = #items > 0 and snap:CreateCompoundClip(items, { name = tl:GetName() .. " - whole edit (Random Edits)" })
    local cmpi = cc and cc:GetMediaPoolItem()
    local frames = cc and (math.floor(cc:GetEnd()) - math.floor(cc:GetStart()))
    proj:SetCurrentTimeline(tl)
    mp:DeleteTimelines({ snap })
    if not (cmpi and frames and frames > 0) then return nil end
    local bin = Bins.packSub(mp, pack, "Whole edits")
    if bin then mp:MoveClips({ cmpi }, bin) end
    Bins.reSnaps[key] = { cmpi, frames, first }
    return cmpi, frames, first
end

-- A MediaIn in comp, loaded with mpi from frame 0 to frames-1. A fresh MediaIn now and then keeps
-- its host clip after the first MediaID (seen on 21.1.1): set it until the right length shows up.
function Bins.reFeed(comp, mpi, frames, hostName, x)
    local mi = comp:AddTool("MediaIn", false, x or -100, 0)
    if not mi then return nil end
    mi:SetInput("DeepOutputMode", 0)
    local ok = false
    for _ = 1, 3 do
        mi:SetInput("MediaID", mpi:GetMediaId())
        local a = mi:GetAttrs() or {}
        ok = tonumber(a.TOOLI_Clip_Length) == frames and a.TOOLS_Clip_Name ~= hostName
        if ok then break end
    end
    if not ok then return nil end
    -- A second MediaIn in a comp picks Layer "1". Plain playback doesn't mind, but ResolveFX
    -- Motion Blur then fetches its neighbour frames from that empty layer: dark or black frames.
    mi:SetInput("Layer", "0")
    mi:SetInput("ClipTimeStart", 0)
    mi:SetInput("ClipTimeEnd", frames - 1)
    -- motion blur (vector or frame blend) reads the frame after: at a source's last frame that would be
    -- empty, so hold it. NOT HoldFirstFrame: that delays the whole clip by that many frames.
    mi:SetInput("HoldLastFrame", 100000)
    return tonumber(mi:GetInput("ClipTimeEnd")) == frames - 1 and mi or nil
end

function Bins.carrier(effect, targetsOverride)
    local tl, proj = currentTimeline()
    if not tl then return "No timeline is open." end
    local preset = refreshPresets()[effect.name:lower()]
    if not preset or (effect.pack and stalePacks[effect.pack.id]) then
        if importPacks(proj, effect.pack) then preset = refreshPresets()[effect.name:lower()] end
    end
    if not preset then
        return "Failed: no preset named '" .. effect.name .. "' - reinstall " .. (effect.pack and effect.pack.name or "the pack")
    end
    local targets, err = targetsOverride, nil
    if not targets then
        targets, err = findTarget(tl, false)
        if not targets then return err end
    end
    local mp = proj:GetMediaPool()
    local playhead = tl:GetCurrentTimecode()
    Bins.reName = effect.name   -- carriers (left out of Whole Timeline snapshots) are known by name
    local placed, failed = 0, nil
    for _, t in ipairs(targets) do
        local shot = t.item
        local item, why
        if not (shot and shot:GetMediaPoolItem()) then
            why = "select a video clip (not an effect clip)"
        else
            local s, e = math.floor(shot:GetStart()), math.floor(shot:GetEnd())
            local track = t.track
            for tr = 1, tl:GetTrackCount("video") do
                for _, other in ipairs(tl:GetItemListInTrack("video", tr)) do
                    if other:GetUniqueId() == shot:GetUniqueId() then track = tr end
                end
            end
            local src, first, frames = Bins.reSource(tl, proj, shot, track, effect.pack)
            if not src then why = first end
            -- the edit around this shot (a failed snapshot only disables Whole Timeline)
            local snap, snapFrames, snapAt
            if src then snap, snapFrames, snapAt = Bins.reSnapshot(tl, proj, effect.pack, s) end
            local dest = src and destinationTrack(tl, track, s, e)
            if src and not dest then why = "could not free up a track above" end
            -- Placed from the shot's frame of the source, so the comp's time roughly matches the
            -- source's frame numbers. The preset's length counts at its own rate (23.976):
            -- place, measure, re-place.
            local request = e - s
            for _ = 1, 3 do
                if not dest then break end
                item = place(mp, preset, dest, s, request, first)
                if not item then why = "Resolve refused to place the clip" break end
                local got = math.floor(item:GetEnd()) - math.floor(item:GetStart())
                if got == e - s and math.floor(item:GetStart()) == s then break end
                tl:DeleteClips({ item }, false); item = nil
                why = "could not fit " .. displayName(effect.name) .. " to the clip"
                request = math.max(1, math.floor(request * (e - s) / math.max(got, 1) + 0.5))
            end
            local comp = item and item:GetFusionCompByIndex(1)
            local rt = comp and comp:FindTool("RE_Time")
            local feed, tlFeed = comp and comp:FindTool("RE_Source"), comp and comp:FindTool("RE_TLSource")
            local macro
            for _, tool in pairs(rt and feed and comp:GetToolList(false) or {}) do
                if type(tool) ~= "number" and tool.ID == "MacroOperator" then macro = tool end
            end
            local mi = macro and Bins.reFeed(comp, src, frames, preset:GetName(), -100)
            local fed = false
            if mi then
                -- A MediaIn can't start before the comp, so it sits at the comp's head (GlobalIn) and
                -- RE_Source shifts it: comp time T shows source frame T - first0, first0 being the
                -- comp time of source frame 0 (shot head = comp start = source frame `first`).
                local r0 = tonumber(comp:GetAttrs().COMPN_RenderStart) or 0
                local first0 = r0 - first
                rt:SetInput("SourceFirst", first0)
                rt:SetInput("SourceLast", first0 + frames - 1)
                feed:SetInput("SourceShift", (tonumber(mi:GetInput("GlobalIn")) or r0) - first0)
                fed = tonumber(rt:GetInput("SourceLast")) == first0 + frames - 1
                      and macro:ConnectInput(macro:FindMainInput(1).ID, mi) and true
                -- the snapshot sits in comp time past the source, with a gap
                local mi2 = fed and snap and tlFeed and Bins.reFeed(comp, snap, snapFrames, preset:GetName(), -100)
                local in2 = mi2 and macro:FindMainInput(2)
                if in2 then
                    local tl0 = first0 + frames + 1000
                    rt:SetInput("TLFirst", tl0)
                    rt:SetInput("TLLast", tl0 + snapFrames - 1)
                    -- "now" in the snapshot (Mode jitter / look back etc. jump from here)
                    if snapAt then pcall(function() rt:SetInput("TLHere", tl0 + (s - snapAt) - r0) end) end
                    tlFeed:SetInput("TLShift", (tonumber(mi2:GetInput("GlobalIn")) or r0) - tl0)
                    macro:ConnectInput(in2.ID, mi2)
                    rt:SetInput("PickFrom", 2)   -- Hub default: Whole Timeline (only when its feed is there)
                end
            end
            if item and not fed then
                tl:DeleteClips({ item }, false); item = nil
                why = "could not load the clip's media into " .. displayName(effect.name)
            end
        end
        if item then
            nameClip(item, effect.name)
            Bins.J.addClip(item, displayName(effect.name))
            placed = placed + 1
        else
            failed = why or "unknown error"
        end
    end
    if playhead then tl:SetCurrentTimecode(playhead) end
    if placed == 0 then return "Failed: " .. (failed or "unknown error") end
    local msg = displayName(effect.name) .. " -> placed over " .. placed .. " clip"
                .. (placed == 1 and "" or "s") .. ", original untouched"
    if failed then msg = msg .. "  (" .. (#targets - placed) .. " failed: " .. failed .. ")" end
    return msg
end

-- "copy" Clip FX (MV Motion Blur Pre / Post). The Hub can't put an Effects-library effect on a clip (no API), so a
-- carrier - a media-pool Fusion Composition with the Edit-page effect on it, from presets.drb - goes on the track
-- above the shot and plays a COPY of the shot: the timeline is duplicated in the background (the only way a script
-- gets a copy of a clip WITH its speed ramp and grade), that copy becomes a compound clip (kept in the pack bin
-- "Sources"), and the temp timeline is deleted. The original clip is never touched: to change its ramp, edit it and
-- apply again (UNDO removes the carrier). Pre goes on the top shot ending at the cut, Post on the top shot starting
-- there (effect clips and earlier MV Motion Blur clips skipped).
function Bins.copyShot(tl, frame, isPre, skip)
    for tr = tl:GetTrackCount("video"), 1, -1 do
        for _, item in ipairs(tl:GetItemListInTrack("video", tr) or {}) do
            local edge = math.floor(isPre and item:GetEnd() or item:GetStart())
            if edge == frame and item:GetMediaPoolItem() and not skip[item:GetName() or ""] then return item, tr end
        end
    end
end

-- A compound of a copy of `shot` (track, start s): duplicate the timeline, wrap the twin, delete the duplicate.
function Bins.copySource(tl, proj, shot, track, s, bin, suffix)
    local mp = proj:GetMediaPool()
    local twin = tl:DuplicateTimeline("VFX HUB copy (temp)")
    if not twin then return nil, "could not copy the clip" end
    proj:SetCurrentTimeline(twin)
    local copy
    for _, item in ipairs(twin:GetItemListInTrack("video", track) or {}) do
        if math.floor(item:GetStart()) == s then copy = item end
    end
    if copy then pcall(function() copy:SetClipEnabled(true) end) end   -- an original switched off earlier
    local wrapped = copy and twin:CreateCompoundClip({ copy }, { name = (shot:GetName() or "clip") .. (suffix or " - MV Motion Blur source") })
    local src = wrapped and wrapped:GetMediaPoolItem()
    proj:SetCurrentTimeline(tl)
    mp:DeleteTimelines({ twin })
    if not src then return nil, "could not wrap the copy of the clip" end
    if bin then mp:MoveClips({ src }, bin) end
    return src
end

-- A carrier preset is 23.976 media, so on a timeline at another rate only some lengths exist (29.97: never 4, 9,
-- 14...; 59.94: about 2 in 5). Finds the longest placement that fits in n frames (place, measure, adjust) and places
-- it against the cut: from s for a Post, ending at s + n for a Pre (atEnd). Returns the item and its length, or nil
-- and why. A placement shorter than n leaves the shot's far frame(s) to the original under it.
-- head (atEnd only): frames of the shot before the n-frame window. The placed Pre gets them, plus any frames the fit
-- left short, as left handle (its left edge can be dragged back to the shot's start); the offset doesn't change the
-- rounding, so lengths are measured without it.
-- MV Motion Blur Pre / Post from the Hub cover at most this many frames at the cut
Bins.COPY_MAX = 15

function Bins.fitPlace(tl, mp, preset, dest, s, n, atEnd, head)
    -- the trial placements (often longer than n) go on a new empty top track: on dest one can run into the clip next
    -- to the window (a Pre placed next to a Post) and Resolve then hands back a dead item
    local probe = tl:AddTrack("video") and tl:GetTrackCount("video") or nil
    local got, best = {}, nil
    local function measure(r)
        if got[r] == nil then
            local item = place(mp, preset, probe or dest, s, r)
            local e0, s0 = item and item:GetEnd(), item and item:GetStart()
            if item then tl:DeleteClips({ item }, false) end
            if not (e0 and s0) then return nil end
            got[r] = math.floor(e0) - math.floor(s0)
        end
        return got[r]
    end
    local r = n
    local g = measure(r)
    if g and g ~= n then r = math.max(1, math.floor(r * n / math.max(g, 1) + 0.5)) end
    for _ = 1, g and 8 or 0 do
        g = measure(r)
        if not g then break end
        if g <= n and (not best or g > got[best]) then best = r end
        if g == n then break end
        if g > n then
            if r == 1 or (got[r - 1] and got[r - 1] <= n) then break end
            r = r - 1
        else
            if got[r + 1] and got[r + 1] > n then break end
            r = r + 1
        end
    end
    if probe then tl:DeleteTrack("video", probe) end
    if not g then return nil, "Resolve refused to place the clip" end
    if not best then return nil end
    local len = got[best]
    local at = atEnd and (s + n - len) or s
    local sf = (atEnd and head) and (head + n - len) or nil
    local item = place(mp, preset, dest, at, best, sf)
    if not item then return nil, "Resolve refused to place the clip" end
    if math.floor(item:GetStart()) ~= at or math.floor(item:GetEnd()) - math.floor(item:GetStart()) ~= len then
        tl:DeleteClips({ item }, false)
        return nil
    end
    return item, len
end

function Bins.copyFx(effect, targetsOverride)
    local tl, proj = currentTimeline()
    if not tl then return "No timeline is open." end
    local playhead = tl:GetCurrentTimecode()   -- before the import: importing the pack's bin moves the playhead
    local preset = refreshPresets()[effect.name:lower()]
    if not preset or (effect.pack and stalePacks[effect.pack.id]) then
        if importPacks(proj, effect.pack) then preset = refreshPresets()[effect.name:lower()] end
        if playhead then tl:SetCurrentTimecode(playhead) end
    end
    if not preset then
        return "Failed: no preset named '" .. effect.name .. "' - reinstall " .. (effect.pack and effect.pack.name or "the pack")
    end
    local targets, err = targetsOverride, nil
    if not targets then
        targets, err = findTarget(tl, true)
        if not targets then return err end
    end
    local skip = {}   -- the pack's own clips are never a shot
    for _, e in ipairs(effect.pack and effect.pack.effects or {}) do skip[e.name] = true end
    local mp = proj:GetMediaPool()
    local isPre = (effect.cat == "PRE")
    local label = displayName(effect.name)
    local placed, failed = 0, nil
    -- one placement per press, decided by the playhead (highlighted clips are ignored, like the MV transitions)
    local one, oneTrack = Bins.cutShot(tl, isPre, skip)
    if one then targets = { { item = one, track = oneTrack, s = math.floor(one:GetStart()), e = math.floor(one:GetEnd()) } }
    else targets = { targets[1] } end
    for _, t in ipairs(targets) do
        local shot, track = one, oneTrack
        if not shot then shot, track = Bins.copyShot(tl, t.s, isPre, skip) end
        if not shot and not isPre and t.item and t.item:GetMediaPoolItem() and not skip[t.item:GetName() or ""] then
            shot, track = t.item, t.track
        end
        if not shot then
            failed = isPre and "no clip ends at this cut" or "no clip starts at this cut"
        else
            local s, e = math.floor(shot:GetStart()), math.floor(shot:GetEnd())
            local n = e - s
            -- only the frames at the cut get the carrier (Bins.COPY_MAX at most; the blur ramp plays out over the
            -- carrier's length), so a long shot doesn't render motion blur end to end; the original stays on
            local m = math.min(n, Bins.COPY_MAX)
            local ws = isPre and (e - m) or s
            local src, why = Bins.copySource(tl, proj, shot, track, s, Bins.packSub(mp, effect.pack, "Sources"))
            local dest = src and destinationTrack(tl, track, ws, ws + m)
            if src and not dest then why = "could not free up a track above" end
            -- the carrier's length counts at its own rate (made at 23.976): Bins.fitPlace finds the longest that fits
            local item, len = nil, m
            if dest then
                -- a Pre gets handles back to the shot's start, so its left edge can be dragged out (stretch)
                item, len = Bins.fitPlace(tl, mp, preset, dest, ws, m, isPre, n - m)
                if not item then why = len or ("could not fit " .. label .. " to the clip") end
            end
            local comp = item and item:GetFusionCompByIndex(1)
            local fed = false
            if comp then
                -- Bins.reFeed: a fresh MediaIn can keep the carrier as its clip, which caps its trim at the carrier's length
                local mi, mo = Bins.reFeed(comp, src, n, effect.name), comp:FindTool("MediaOut1")
                if mi and mo then
                    -- the MediaIn keeps the whole shot (reFeed: ClipTime 0..n-1), so a carrier stretched by hand shows
                    -- real frames. Comp time t is the shot's frame t (a Pre starts at its handles), but the MediaIn's
                    -- GlobalIn sticks at the comp's start when it was loaded, also after the left edge is dragged out:
                    -- a TimeStretcher at time + GlobalIn lines the two up again.
                    local out, g = mi, tonumber(mi:GetInput("GlobalIn")) or 0
                    if g ~= 0 then
                        out = comp:AddTool("TimeStretcher", false, -50, 0)
                        if out and out:ConnectInput("Input", mi) then
                            out.SourceTime:SetExpression("time + " .. g)
                            if tonumber(out:GetInput("SourceTime", g)) ~= 2 * g then out = nil end
                        else
                            out = nil
                        end
                    end
                    -- past the shot's last frame (a Post pulled beyond its shot) the carrier turns transparent, so the
                    -- next shot under it shows instead of a held frame (the hold stays for motion blur to read)
                    local bg, dv = out and comp:AddTool("Background", false, -50, 1), out and comp:AddTool("Dissolve", false, 0, 1)
                    if bg and dv and dv:ConnectInput("Background", out) and dv:ConnectInput("Foreground", bg) then
                        bg:SetInput("TopLeftAlpha", 0)
                        dv.Mix:SetExpression("iif(time > " .. (n - 1) .. ", 1, 0)")
                        if tonumber(dv:GetInput("Mix", n)) == 1 and tonumber(dv:GetInput("Mix", n - 1)) == 0 then out = dv end
                    end
                    fed = out and tonumber(mi:GetInput("ClipTimeEnd")) == n - 1 and mo:ConnectInput("Input", out) and true or false
                end
            end
            if item and not fed then
                tl:DeleteClips({ item }, false); item = nil
                why = "could not load the clip into " .. label
            end
            if item then
                nameClip(item, effect.name)
                Bins.J.addClip(item, label)
                placed = placed + 1
            else
                failed = why or "unknown error"
            end
        end
    end
    if playhead then tl:SetCurrentTimecode(playhead) end
    if placed == 0 then return "Failed: " .. (failed or "unknown error") end
    local msg = label .. " -> placed at the cut"
    if failed then msg = msg .. "  (" .. (#targets - placed) .. " failed: " .. failed .. ")" end
    return msg
end

-- The shot at the playhead's cut for a Pre (ends there) / Post (starts there) - shared by copyFx and cutCarrier.
function Bins.cutShot(tl, isPre, skip)
    local ph = playheadFrame(tl)
    local one, oneTrack
    if ph then
        -- the cut: the playhead's own frame if a clip starts / ends there, else the NEAREST cut - a real cut (a clip
        -- ends and another starts) wins over a plain edge (the start / end of the edit)
        local starts, ends = {}, {}
        for tr = 1, tl:GetTrackCount("video") do
            for _, item in ipairs(tl:GetItemListInTrack("video", tr) or {}) do
                if item:GetMediaPoolItem() and not skip[item:GetName() or ""] then
                    starts[math.floor(item:GetStart())] = true; ends[math.floor(item:GetEnd())] = true
                end
            end
        end
        local cut
        if starts[ph] or ends[ph] then cut = ph end
        for _, realOnly in ipairs({ true, false }) do
            if cut then break end
            local best
            for f in pairs(realOnly and starts or {}) do
                if ends[f] and (not best or math.abs(f - ph) < math.abs(best - ph)) then best = f end
            end
            if not realOnly then
                for _, set in ipairs({ starts, ends }) do
                    for f in pairs(set) do if not best or math.abs(f - ph) < math.abs(best - ph) then best = f end end
                end
            end
            cut = best
        end
        if cut then one, oneTrack = Bins.copyShot(tl, cut, isPre, skip) end
    end
    return one, oneTrack
end

-- Random Edits Pre / Post (carrier kind with a PRE / POST variant). A Random Edits generator (packsrc\random-edits,
-- authoring\build_hub_drb.py) goes on the track above the shot for the last / first Bins.RE_CUT_FRAMES at the
-- playhead's cut and is fed like Bins.carrier: the shot's whole graded file (+ the Whole Timeline snapshot). Chunks
-- that don't jump are transparent, so the original clip shows through untouched. Hidden ranges (comp time):
-- ShotFirst/ShotLast = the shot (This Clip), SourceFirst/SourceLast = the file, TLFirst/TLLast = the snapshot.
-- The generator starts at the source frame under it, so its edge can be dragged out (comp time keeps lining up).
Bins.RE_CUT_FRAMES = 12   -- user 2026-11-07 (was 2 seconds)

function Bins.cutCarrier(effect, targetsOverride)
    local tl, proj = currentTimeline()
    if not tl then return "No timeline is open." end
    local playhead = tl:GetCurrentTimecode()
    local preset = refreshPresets()[effect.name:lower()]
    if not preset or (effect.pack and stalePacks[effect.pack.id]) then
        if importPacks(proj, effect.pack) then preset = refreshPresets()[effect.name:lower()] end
        if playhead then tl:SetCurrentTimecode(playhead) end
    end
    if not preset then
        return "Failed: no preset named '" .. effect.name .. "' - reinstall " .. (effect.pack and effect.pack.name or "the pack")
    end
    local skip = {}
    for _, e in ipairs(effect.pack and effect.pack.effects or {}) do skip[e.name] = true end
    local isPre = (effect.cat == "PRE")
    local whole = not (effect.cat == "PRE" or effect.cat == "POST")   -- plain Random Edits: the whole selected shot
    local label = displayName(effect.name)
    local shot, track
    if whole then
        local targets, err = targetsOverride, nil
        if not targets then targets, err = findTarget(tl, false) end
        local t = type(targets) == "table" and targets[1]
        if not t then return err or "Select a clip first." end
        shot = t.item
        if not (shot and shot:GetMediaPoolItem()) then return "Failed: select a video clip (not an effect clip)" end
        for tr = 1, tl:GetTrackCount("video") do
            for _, other in ipairs(tl:GetItemListInTrack("video", tr) or {}) do
                if other:GetUniqueId() == shot:GetUniqueId() then track = tr end
            end
        end
    else
        shot, track = Bins.cutShot(tl, isPre, skip)
    end
    if not shot and not whole then
        local targets = targetsOverride or findTarget(tl, true)
        local t = type(targets) == "table" and targets[1]
        if t then
            shot, track = Bins.copyShot(tl, t.s, isPre, skip)
            if not shot and not isPre and t.item and t.item:GetMediaPoolItem() and not skip[t.item:GetName() or ""] then
                shot, track = t.item, t.track
            end
        end
    end
    if not shot then return "Failed: " .. (isPre and "no clip ends at this cut" or "no clip starts at this cut") end
    local mp = proj:GetMediaPool()
    local s, e = math.floor(shot:GetStart()), math.floor(shot:GetEnd())
    local n = e - s
    local m = whole and n or math.max(1, math.min(n, Bins.RE_CUT_FRAMES))
    local ws = isPre and (e - m) or s
    Bins.reName = effect.name
    local item, why
    local src, first, frames = Bins.reSource(tl, proj, shot, track, effect.pack)
    if not src then why = first end
    local snap, snapFrames, snapAt
    if src then snap, snapFrames, snapAt = Bins.reSnapshot(tl, proj, effect.pack, s) end
    -- the shot as edited (grade, transform, speed ramp) for the frames that don't jump: the carrier never needs the
    -- clip under it (it is opaque - a transparent carrier went black with that clip switched off)
    local shotSrc = src and Bins.copySource(tl, proj, shot, track, s, Bins.packSub(mp, effect.pack, "Shot copies"), " - Random Edits shot")
    local dest = src and destinationTrack(tl, track, ws, ws + m)
    if src and not dest then why = "could not free up a track above" end
    -- comp time = source frame numbers: placed from the source frame under the window's first frame
    local at0 = src and (first + (ws - s))
    local request = m
    for _ = 1, 3 do
        if not dest then break end
        item = place(mp, preset, dest, ws, request, at0)
        if not item then why = "Resolve refused to place the clip" break end
        local got = math.floor(item:GetEnd()) - math.floor(item:GetStart())
        if got == m and math.floor(item:GetStart()) == ws then break end
        tl:DeleteClips({ item }, false); item = nil
        why = "could not fit " .. label .. " to the cut"
        request = math.max(1, math.floor(request * m / math.max(got, 1) + 0.5))
    end
    local comp = item and item:GetFusionCompByIndex(1)
    local host, feed, tlFeed = comp and comp:FindTool("REIn"), comp and comp:FindTool("RE_Source"), comp and comp:FindTool("RE_TLSource")
    local macro
    for _, tool in pairs(host and feed and comp:GetToolList(false) or {}) do
        if type(tool) ~= "number" and tool.ID == "MacroOperator" then macro = tool end
    end
    local mi = macro and Bins.reFeed(comp, src, frames, preset:GetName(), -100)
    local fed = false
    if mi then
        local r0 = tonumber(comp:GetAttrs().COMPN_RenderStart) or 0
        local first0 = r0 - at0   -- comp time of the file's frame 0
        host:SetInput("SourceFirst", first0)
        host:SetInput("SourceLast", first0 + frames - 1)
        host:SetInput("ShotFirst", first0 + first)
        host:SetInput("ShotLast", first0 + first + n - 1)
        feed:SetInput("SourceShift", (tonumber(mi:GetInput("GlobalIn")) or r0) - first0)
        fed = tonumber(host:GetInput("ShotLast")) == first0 + first + n - 1
              and macro:ConnectInput(macro:FindMainInput(1).ID, mi) and true
        -- RE_Shot: comp time T = timeline frame ws + T - r0 = the copy's frame ws - s + T - r0
        local rs, in3 = comp:FindTool("RE_Shot"), macro:FindMainInput(3)
        local mi3 = fed and rs and in3 and shotSrc and Bins.reFeed(comp, shotSrc, n, preset:GetName(), -100)
        if mi3 then
            rs:SetInput("ShotShift", (tonumber(mi3:GetInput("GlobalIn")) or r0) + (ws - s) - r0)
            fed = macro:ConnectInput(in3.ID, mi3) and true or false
        elseif fed and rs and in3 then
            -- no copy (it failed): the shot's frames from the file instead (no speed ramp / transform)
            rs:SetInput("ShotShift", feed:GetInput("SourceShift"))
            fed = macro:ConnectInput(in3.ID, mi) and true or false
        else
            fed = false
        end
        local mi2 = fed and snap and tlFeed and Bins.reFeed(comp, snap, snapFrames, preset:GetName(), -100)
        local in2 = mi2 and macro:FindMainInput(2)
        if in2 then
            local tl0 = first0 + frames + 1000
            host:SetInput("TLFirst", tl0)
            host:SetInput("TLLast", tl0 + snapFrames - 1)
            tlFeed:SetInput("TLShift", (tonumber(mi2:GetInput("GlobalIn")) or r0) - tl0)
            -- where "now" is in the snapshot (it starts at the stretch's first frame): small graph values jitter
            -- around it instead of jumping across the edit
            if snapAt then host:SetInput("TLHere", tl0 + (ws - snapAt) - r0) end
            macro:ConnectInput(in2.ID, mi2)
            host:SetInput("PickFrom", 2)   -- Hub default: Whole Timeline (only when its feed is there)
        end
        -- a fresh Seed per placement: a Pre and a Post (BOTH) never repeat each other's picks
        if fed then host:SetInput("Seed", math.floor(math.random() * 4900 + 100) / 1000) end
    end
    if item and not fed then
        tl:DeleteClips({ item }, false); item = nil
        why = "could not load the clip's media into " .. label
    end
    if playhead then tl:SetCurrentTimecode(playhead) end
    if not item then return "Failed: " .. (why or "unknown error") end
    nameClip(item, effect.name)
    Bins.J.addClip(item, label)
    return label .. (whole and " -> placed over the clip, original untouched" or " -> placed at the cut")
end

local function applyClipEffect(effect, targetsOverride)
    -- all Random Edits carriers (plain, Pre, Post) share one placement since 2026-11-07 (Bins.carrier = the old plain one)
    if effect.carrier then return Bins.cutCarrier(effect, targetsOverride) end
    if effect.carrier then return Bins.carrier(effect, targetsOverride) end
    if effect.copyfx then return Bins.copyFx(effect, targetsOverride) end
    local tl, proj = currentTimeline()
    if not tl then return "No timeline is open." end
    if not fileExists(effect.setting) then return "Failed: " .. effect.name .. " is missing from its pack" end
    local targets, err = targetsOverride, nil
    if not targets then
        targets, err = findTarget(tl, false)
        if not targets then return err end
    end
    local mp = proj:GetMediaPool()
    local playhead = tl:GetCurrentTimecode()
    local isPre = (effect.cat == "PRE")
    local placed, failed = 0, nil
    -- effect.direct: the comp goes straight onto the selected clip, no duplicate.
    -- effect.onClip (pack "clip | direct") does the same for PRE / POST: Pre on the shot that ends at the cut,
    -- Post on the one that starts there - the clip keeps its grade and stays under any adjustment clips.
    -- A comp that fails to load is removed again; the clip itself is never deleted.
    local onClipPP = effect.onClip and (effect.cat == "PRE" or effect.cat == "POST")
    if effect.direct or onClipPP then
        -- onClipTop: the highest footage clip with a cut at the frame (Post: starts there, Pre: ends there);
        -- adjustment / effect clips have no media pool item and are skipped
        local function onClipTop(frame)
            for tr = tl:GetTrackCount("video"), 1, -1 do
                for _, item in ipairs(tl:GetItemListInTrack("video", tr) or {}) do
                    local edge = math.floor(isPre and item:GetEnd() or item:GetStart())
                    if edge == frame and item:GetMediaPoolItem() then return item end
                end
            end
        end
        for _, t in ipairs(targets) do
            local shot = t.item
            if onClipPP then
                local ph = playheadFrame(tl)
                shot = (ph and onClipTop(ph)) or onClipTop(t.s)
                if not shot and not isPre then shot = t.item end
            end
            if not (shot and shot:GetMediaPoolItem()) then
                failed = (onClipPP and isPre) and "no shot ends at this cut" or "select a video clip (not an effect clip)"
            else
                local before = {}
                for _, n in ipairs(shot:GetFusionCompNameList() or {}) do before[n] = true end
                local comp = shot:ImportFusionComp(effect.setting)
                local macro
                if comp then
                    for _, tool in pairs(comp:GetToolList(false)) do
                        if type(tool) ~= "number" and tool.ID == "MacroOperator" then macro = tool end
                    end
                end
                if not macro then
                    for _, n in ipairs(shot:GetFusionCompNameList() or {}) do
                        if not before[n] then shot:DeleteFusionCompByName(n) end
                    end
                    failed = "could not load " .. effect.name
                else
                    local mediaIn  = comp:AddTool("MediaIn",  false, -100, 0)
                    local mediaOut = comp:AddTool("MediaOut", false,  400, 0)
                    mediaIn:SetInput("DeepOutputMode", 0)
                    macro:ConnectInput(macro:FindMainInput(1).ID, mediaIn)
                    mediaOut:ConnectInput("Input", macro)
                    for _, n in ipairs(shot:GetFusionCompNameList() or {}) do
                        if not before[n] then Bins.J.addComp(shot, n, displayName(effect.name)) end
                    end
                    placed = placed + 1
                end
            end
        end
        if playhead then tl:SetCurrentTimecode(playhead) end
        if placed == 0 then return "Failed: " .. (failed or "unknown error") end
        local msg = displayName(effect.name) .. " -> applied to " .. placed .. " clip" .. (placed == 1 and "" or "s")
        if failed then msg = msg .. "  (" .. (#targets - placed) .. " failed: " .. failed .. ")" end
        return msg
    end
    for _, t in ipairs(targets) do
        local shot = t.item
        if isPre then
            shot = nil
            for _, item in ipairs(tl:GetItemListInTrack("video", t.track)) do
                if math.floor(item:GetEnd()) == t.s and item:GetMediaPoolItem() then shot = item end
            end
        end
        local mpi = shot and shot:GetMediaPoolItem()
        if not shot then
            failed = "no shot ends at this cut"
        elseif not mpi then
            failed = "that clip has no source media to duplicate"
        else
            local s, e  = math.floor(shot:GetStart()), math.floor(shot:GetEnd())
            local left  = shot:GetLeftOffset()
            local track = t.track
            for tr = 1, tl:GetTrackCount("video") do
                for _, item in ipairs(tl:GetItemListInTrack("video", tr)) do
                    if item:GetUniqueId() == shot:GetUniqueId() then track = tr end
                end
            end
            if mpi:GetClipProperty("Type") == "Multicam" then
                local why
                mpi, left, why = angleSource(tl, proj, shot, track)
                if not mpi then failed = why end
            end
            local n = effect.clipLen
            if mpi and n and n > 0 and (effect.cat == "PRE" or effect.cat == "POST") and e - s > n then
                if isPre then left = left + (e - n - s); s = e - n else e = s + n end
            end
            local dest = mpi and destinationTrack(tl, track, s, e)
            local copy
            if dest then
                -- Source frames count at the file's own rate, so a file at another rate
                -- than the timeline (24 on 23.976, 30 on 29.97...) lands a frame off.
                -- Place, measure against the original, nudge, retry (2 tries typical).
                local k = (tonumber(mpi:GetClipProperty("FPS")) or 0) / (tonumber(tl:GetSetting("timelineFrameRate")) or 0)
                if not (k > 0 and k < 1000) then k = 1 end
                local sf, ef = left * k, (left + e - s) * k
                for _ = 1, 4 do
                    copy = place(mp, mpi, dest, s, ef - sf, sf)
                    if not copy or copy:GetStart() == nil then copy = nil break end
                    local gs, ge, gl = math.floor(copy:GetStart()), math.floor(copy:GetEnd()), copy:GetLeftOffset()
                    if gs == s and ge == e and gl == left then break end
                    tl:DeleteClips({ copy }, false); copy = nil
                    local dl = left - gl
                    sf = sf + dl * k
                    ef = ef + (dl + (e - ge) - (s - gs)) * k
                end
            end
            if not mpi then
                -- already reported
            elseif not dest then
                failed = "could not free up a track above"
            elseif not copy then
                failed = "could not line the duplicate up with the original"
            elseif copy:GetLeftOffset() ~= left or math.floor(copy:GetStart()) ~= s
                   or math.floor(copy:GetEnd()) ~= e then
                tl:DeleteClips({ copy }, false)
                failed = "duplicate did not line up with the original"
            else
                local comp = copy:ImportFusionComp(effect.setting)
                local macro
                if comp then
                    for _, tool in pairs(comp:GetToolList(false)) do
                        if type(tool) ~= "number" and tool.ID == "MacroOperator" then macro = tool end
                    end
                end
                if not macro then
                    tl:DeleteClips({ copy }, false)
                    failed = "could not load " .. effect.name
                else
                    local mediaIn  = comp:AddTool("MediaIn",  false, -100, 0)
                    local mediaOut = comp:AddTool("MediaOut", false,  400, 0)
                    mediaIn:SetInput("DeepOutputMode", 0)
                    macro:ConnectInput(macro:FindMainInput(1).ID, mediaIn)
                    mediaOut:ConnectInput("Input", macro)
                    Bins.J.addClip(copy, displayName(effect.name))
                    placed = placed + 1
                end
            end
        end
    end
    if playhead then tl:SetCurrentTimecode(playhead) end
    if placed == 0 then return "Failed: " .. (failed or "unknown error") end
    local msg = displayName(effect.name) .. " -> duplicated " .. placed .. " clip"
                .. (placed == 1 and "" or "s") .. ", original untouched"
    if failed then msg = msg .. "  (" .. (#targets - placed) .. " failed: " .. failed .. ")" end
    return msg
end

-- The media item for a "media" effect, imported into its pack's bin once.
local function mediaItem(effect, proj)
    local key = effect.name:lower()
    if presetIndex[key] then return presetIndex[key] end
    if not effect.media or not fileExists(effect.media) then return nil end
    local mp = proj:GetMediaPool()
    local root, previous = mp:GetRootFolder(), mp:GetCurrentFolder()
    local bin = Bins.pack(mp, effect.pack, true)
    local item
    if bin and mp:SetCurrentFolder(bin) then
        local added = mp:ImportMedia({ effect.media })
        item = added and added[1]
        if item then item:SetClipProperty("Clip Name", effect.name) end
    end
    if previous then mp:SetCurrentFolder(previous) end
    if item then presetIndex[key] = item end
    return item
end

-- targetsOverride lets Auto VFX drive this per cut.
local function applyEffect(effect, targetsOverride)
    if effect.clip then return applyClipEffect(effect, targetsOverride) end
    if effect.transition then return Bins.applyTransition(effect, targetsOverride) end

    local tl, proj = currentTimeline()
    if not tl then return "No timeline is open." end

    local preset
    if effect.kind == "media" then
        refreshPresets()
        preset = mediaItem(effect, proj)
        if not preset then return "Failed: " .. effect.name .. " media is missing from its pack" end
    else
        preset = refreshPresets()[effect.name:lower()]
        -- First use in a project, or an updated pack: pull the packs in automatically.
        if not preset or (effect.pack and stalePacks[effect.pack.id]) then
            if importPacks(proj, effect.pack) then preset = refreshPresets()[effect.name:lower()] end
        end
        if not preset then
            return "Failed: no preset named '" .. effect.name .. "' - reinstall " .. (effect.pack and effect.pack.name or "the pack")
        end
    end

    local targets, err = targetsOverride, nil
    if not targets then
        targets, err = findTarget(tl, true)
        if not targets then return err end
    end

    -- One placement per cut: clips highlighted on several tracks (V1 + V2 stacked, a clip FX duplicate over its
    -- shot) share a cut, and each used to get its own Pre / Post there. The top track's clip wins, so the effect
    -- still lands above everything at that cut.
    do
        local byCut, order = {}, {}
        for _, t in ipairs(targets) do
            local k = t.playhead and ("p" .. t.playhead) or t.s
            if not byCut[k] then order[#order + 1] = k; byCut[k] = t
            elseif (t.track or 0) > (byCut[k].track or 0) then byCut[k] = t end
        end
        targets = {}
        for _, k in ipairs(order) do targets[#targets + 1] = byCut[k] end
    end
    local startsAt = {}   -- the cuts the targets start at (see the Pre fallback below)
    for _, t in ipairs(targets) do startsAt[t.s] = true end

    local mp = proj:GetMediaPool()
    local placed, failed, dropped, skipped = 0, nil, nil, 0
    -- Each preset keeps its designed duration.
    local natural = tonumber(preset:GetClipProperty("Frames"))
    local playhead = tl:GetCurrentTimecode()
    -- A Pre runs out exactly where the clip starts; a Post starts at its head.
    local isPre = (effect.cat == "PRE")
    -- per timeline rate: the same preset lands at another length on a 29.97 timeline
    local key  = effect.name:lower() .. "@" .. tostring(effect.pack and Bins.rateTag(tl, effect.pack) or "")
    local full = (natural and natural > 0) and natural or nil
    local function lengthOf(item) return math.floor(item:GetEnd()) - math.floor(item:GetStart()) end

    -- effect.place (titles, lyrics, overlays) instead of Pre/Post:
    --   START    at the clip's head, own length       PLAYHEAD at the playhead, own length
    --   ONCUT    centred on the cut at the clip's head FULL     at the head, trimmed to the clip
    local mode = effect.place
    local function anchor(t, len)
        if mode == "PLAYHEAD" then return t.playhead end
        if mode == "ONCUT" then return t.s - math.floor(len / 2) end
        if mode then return t.s end
        return isPre and ((t.preCut or t.s) - len) or t.s
    end
    Bins.preNote = nil

    for _, t in ipairs(targets) do
        local span = t.e - t.s
        local expect = trueLength[key] or full or span
        local request = full or span
        if mode == "FULL" then
            if expect > span then
                request = math.max(1, math.floor(span * request / expect + 0.5)); expect = span
            end
        elseif mode == "FIT" then
            -- exactly the clip (the 2WIN text animations re-time to any length),
            -- but never squeezed under FIT_MIN frames
            local want = math.max(span, FIT_MIN)
            request = math.max(1, math.floor(want * request / expect + 0.5)); expect = want
        elseif not mode then
            -- a Post fits its clip, but squeezed under POST_MIN frames it looks rushed
            if not isPre and expect > span then expect = math.max(span, math.min(expect, POST_MIN)) end
            if trueLength[key] and expect < trueLength[key] then
                request = math.max(1, math.floor(expect * request / trueLength[key] + 0.5))
            end
        end
        -- a Pre needs footage before the cut at the clip's head. Short of it, it still goes on: shortened to the
        -- frames there are, or with none at all (the clip starts the timeline) on the clip's own end cut
        -- (the clip-end fallback is skipped when the next clip is selected too: its own Pre lands on that same cut,
        -- and a first clip used to get a second Pre there)
        local skipHere = false
        if isPre and not mode and t.s - expect < tl:GetStartFrame() then
            local room = t.s - tl:GetStartFrame()
            if room < 1 and startsAt[t.e] then skipHere = true
            elseif room < 1 then t.preCut, room = t.e, span; Bins.preNote = " at the clip's end (nothing before it)" end
            if room < expect then request = math.max(1, math.floor(room * request / expect + 0.5)); expect = room end
        end
        -- several clips highlighted: the first one's Post at the very start of the timeline sits on no cut (and
        -- stacks over the next clip's Pre when the clip is short), so it is left out; one clip alone still gets it
        if not isPre and not mode and #targets > 1 and t.s <= tl:GetStartFrame() then skipHere = true end
        local at = (not skipHere) and anchor(t, expect)
        if skipHere then
            skipped = skipped + 1   -- nothing to place: that cut gets the next clip's Pre
        elseif not at then
            failed = "could not read the playhead"
        elseif at < tl:GetStartFrame() then
            failed = isPre and "not enough footage before this cut" or "not enough room before this cut"
        else
            local dest = destinationTrack(tl, t.track, at, at + expect)
            if not dest then
                failed = "could not free up a track above"
            else
                local item = place(mp, preset, dest, at, request)
                if not item then
                    failed = "Resolve refused to place the clip"
                else
                    local got = lengthOf(item)
                    if request == full then trueLength[key] = got end
                    -- On first use the real length was unknown, so a Pre (or a
                    -- centred overlay) may have landed off: put it where it belongs.
                    local fixed = anchor(t, got)
                    if (isPre or mode == "ONCUT") and fixed ~= at then
                        tl:DeleteClips({ item }, false)
                        if fixed < tl:GetStartFrame() then
                            -- longer than the frames before the cut: shortened to fit them
                            local room = (t.preCut or t.s) - tl:GetStartFrame()
                            request = math.max(1, math.floor(room * request / got + 0.5))
                            item = place(mp, preset, dest, tl:GetStartFrame(), request)
                            if item then got = lengthOf(item)
                            else failed = "Resolve refused the corrected placement" end
                        else
                            item = place(mp, preset, dest, fixed, request)
                            if item then got = lengthOf(item)
                            else failed = "Resolve refused the corrected placement" end
                        end
                    end
                    -- A Post (or FULL CLIP overlay) longer than the clip: on first use its
                    -- real length wasn't known, so trim it to the clip like later uses are
                    -- (a Post not below POST_MIN frames).
                    -- FIT TO CLIP likewise lands exactly on the clip (FIT_MIN at least).
                    local want = (mode == "FULL") and span or (mode == "FIT") and math.max(span, FIT_MIN)
                                 or math.max(span, math.min(got, POST_MIN))
                    if item and (((not mode and not isPre) or mode == "FULL") and got > want
                                 or mode == "FIT" and got ~= want) then
                        tl:DeleteClips({ item }, false)
                        item = place(mp, preset, dest, at, math.max(1, math.floor(want * request / got + 0.5)))
                        if item then got = lengthOf(item)
                        else failed = "Resolve refused the trimmed placement" end
                    end
                    if item then
                        placed = placed + 1; dropped = got; nameClip(item, effect.name)
                        Bins.J.addClip(item, displayName(effect.name))
                        if effect.feed and not mode then
                            local why = Bins.inkFeed(tl, proj, item, effect, isPre, t.preCut or t.s)
                            if why then Bins.preNote = (Bins.preNote or "") .. "  (" .. why .. ")" end
                        end
                    end
                end
            end
        end
    end

    if playhead then tl:SetCurrentTimecode(playhead) end
    if placed == 0 then return "Failed: " .. (failed or "unknown error") end
    local msg = displayName(effect.name) .. " -> " .. (dropped or natural or "?") .. "f on "
                .. placed .. " clip" .. (placed == 1 and "" or "s") .. (Bins.preNote or "")
    if failed then msg = msg .. "  (" .. (#targets - placed - skipped) .. " failed)" end
    return msg
end

-- "feed" effects (Ink Dissolve Pre / Post): an adjustment clip only sees the frame under it, so the shot on the other
-- side of the cut is plugged into the macro's second input ("Other Shot"): a MediaIn of that shot's own file, timed by
-- the macro's IKFeed TimeSpeed (Delay) so a Pre gets the next shot's frames BEFORE its head and a Post the previous
-- shot's frames AFTER its tail (the file's own handles), and placed by IKXf with the shot's Edit-page Zoom / Position /
-- Rotation / Flip. Its color grade is not carried (a compound copy comes out black inside an Edit-page effect).
-- The comp is the clip's Edit-page Fusion effect (Effect API, Resolve 21). Returns nil, or why the feed failed (the
-- clip stays: the black-ink look).
function Bins.inkFeed(tl, proj, item, effect, isPre, cut)
    local skip = {}
    for _, e in ipairs(effect.pack and effect.pack.effects or {}) do skip[e.name] = true end
    local other = Bins.copyShot(tl, cut, not isPre, skip)
    local mpi = other and other:GetMediaPoolItem()
    if not mpi then return "no shot on the other side of the cut" end
    local comp
    pcall(function()
        for _, fx in ipairs(item:GetEffects("fusion") or {}) do
            local c = fx:GetFusionComp()
            if c and c:FindTool("IKFeed") then comp = c end
        end
    end)
    if not comp then return "the other shot needs DaVinci Resolve 21 or newer" end
    local feed, xf = comp:FindTool("IKFeed"), comp:FindTool("IKXf")
    local macro
    for _, tool in pairs(comp:GetToolList(false)) do
        if type(tool) ~= "number" and tool.ID == "MacroOperator" then macro = tool end
    end
    local frames = tonumber(mpi:GetClipProperty("Frames")) or 0
    local mi = macro and frames > 0 and Bins.reFeed(comp, mpi, frames, effect.name, -100)
    if not mi then return "could not feed the other shot" end
    -- comp time T is timeline frame istart + T - r0; the other shot shows source frame src0 + (f - s0) there
    -- (GetLeftOffset = the file frame at the shot's head; GetSourceStartFrame is one off on some clips)
    local okS, src0 = pcall(function() return other:GetLeftOffset() end)
    src0 = okS and tonumber(src0) or 0
    local s0, istart = math.floor(other:GetStart()), math.floor(item:GetStart())
    local r0 = tonumber(comp:GetAttrs().COMPN_RenderStart) or 0
    local gi = tonumber(mi:GetInput("GlobalIn")) or r0
    -- the MediaIn shows file frame T' - gi at T'; TimeSpeed delay d shows it at T' + d
    feed:SetInput("Delay", r0 + s0 - gi - src0 - istart)
    if xf then
        local function prop(k, d) local ok, v = pcall(function() return other:GetProperty(k) end); return ok and tonumber(v) or d end
        local w = tonumber(tl:GetSetting("timelineResolutionWidth")) or 1920
        local h = tonumber(tl:GetSetting("timelineResolutionHeight")) or 1080
        local zx, zy = prop("ZoomX", 1), prop("ZoomY", 1)
        xf:SetInput("Size", zx)
        xf:SetInput("Aspect", (zx ~= 0) and (zy / zx) or 1)
        xf:SetInput("Center", { 0.5 + prop("Pan", 0) / w, 0.5 + prop("Tilt", 0) / h })
        xf:SetInput("Angle", prop("RotationAngle", 0))
        local okF, fx = pcall(function() return other:GetProperty("FlipX") end)
        local okV, fy = pcall(function() return other:GetProperty("FlipY") end)
        xf:SetInput("FlipHoriz", (okF and (fx == true or fx == 1 or fx == "1")) and 1 or 0)
        xf:SetInput("FlipVert", (okV and (fy == true or fy == 1 or fy == "1")) and 1 or 0)
    end
    if not macro:ConnectInput(macro:FindMainInput(2).ID, mi) then return "could not connect the other shot" end
    return nil
end

-- A transition effect (pack.txt kind "transition", e.g. Ink Dissolve): a real Fusion transition from the
-- pack's drfx, put on the cut at the head of each target clip with TimelineItem:AddTransition (Resolve 21+).
-- Both shots are inside it, so the outgoing one can bleed into the incoming one. PRE ends at the cut
-- (alignment left), POST starts at it (right), BOTH is centred on it. Needs handles on the side(s) it covers.
function Bins.applyTransition(effect, targetsOverride)
    local tl = currentTimeline()
    if not tl then return "No timeline is open." end
    local targets, err = targetsOverride, nil
    if not targets then
        targets, err = findTarget(tl, true)
        if not targets then return err end
    end
    local fps = tonumber(tl:GetSetting("timelineFrameRate")) or 24
    local dur = math.max(2, math.floor((effect.transLen or 12) * fps / 24 + 0.5))
    local align = (effect.cat == "PRE") and "left" or (effect.cat == "BOTH") and "center" or "right"
    local seen, placed, failed, noCut = {}, 0, nil, 0
    for _, t in ipairs(targets) do
        local cut = math.floor(t.s)
        if not seen[cut] then
            seen[cut] = true
            -- the footage that starts at this cut, on the target's track (the target itself, normally)
            local item = t.item
            if t.track and math.floor(item:GetStart()) ~= cut then
                for _, it in ipairs(tl:GetItemListInTrack("video", t.track) or {}) do
                    if math.floor(it:GetStart()) == cut and it:GetMediaPoolItem() then item = it end
                end
            end
            -- a cut needs a shot before it on the same track
            local before = false
            for _, it in ipairs(tl:GetItemListInTrack("video", t.track or 1) or {}) do
                if math.floor(it:GetEnd()) == cut and it:GetMediaPoolItem() then before = true end
            end
            if not before or cut <= tl:GetStartFrame() then
                noCut = noCut + 1
            else
                local ok, tr = pcall(function()
                    return item:AddTransition({ type = effect.transition, category = "fusion", position = "start",
                                                alignment = align, duration = dur })
                end)
                if not ok then
                    failed = "transitions need DaVinci Resolve 21 or newer"
                elseif not tr then
                    failed = "Resolve refused it - the shots need " .. dur .. " spare frames (handles) at the cut,"
                             .. " or use Effects > Video Transitions > " .. effect.transition
                else
                    placed = placed + 1
                    Bins.J.addClip(tr, displayName(effect.name))
                end
            end
        end
    end
    if placed == 0 then
        if failed then return "Failed: " .. failed end
        return "Failed: " .. displayName(effect.name) .. " goes on a cut - put the playhead on a cut between two shots"
    end
    local msg = displayName(effect.name) .. " -> " .. dur .. "f transition on " .. placed .. " cut" .. (placed == 1 and "" or "s")
    if failed then msg = msg .. "  (some failed: " .. failed .. ")" end
    return msg
end

-- Placement actions besides PRE / BOTH / POST (see placementMode):
--   START PLAYHEAD ONCUT FULL  - titles, lyrics, overlays at their own length
--   DUPLICATE DIRECT           - clip FX on a duplicate of the shot, or on the shot itself
--   FIT                        - lyrics: the head of the clip to its end, stretched or squeezed
local PLACE_ACTIONS = { START = true, PLAYHEAD = true, ONCUT = true, FULL = true, FIT = true }

-- "Both" is the two variants in sequence; each anchors itself.
local function applyGroup(group, which, targetsOverride)
    Bins.J.modLast = nil
    Bins.J.begin(displayName(group.base))
    local ok, res = pcall(Bins.J.inner, group, which, targetsOverride)
    Bins.J.finish()
    if not ok then error(res, 0) end
    return res
end

function Bins.J.inner(group, which, targetsOverride)
    local wanted = {}
    if PLACE_ACTIONS[which] or which == "DUPLICATE" or which == "DIRECT" then
        local src = group.only or group.post or group.pre
        local effect = {}
        for k, v in pairs(src) do effect[k] = v end
        if which == "DUPLICATE" or which == "DIRECT" then
            if not effect.clip then return displayName(group.base) .. " is not a clip effect" end
            effect.direct, effect.cat = (which == "DIRECT"), "ONLY"
        else
            effect.place, effect.cat = which, "POST"
        end
        local tl = currentTimeline()
        if not tl then return "No timeline is open." end
        local targets, err = targetsOverride, nil
        if not targets then
            targets, err = findTarget(tl, not effect.clip)
            if not targets then return err end
        end
        if which == "PLAYHEAD" then
            -- one placement, at the playhead, above the first target's track
            targets = { { item = targets[1].item, track = targets[1].track, s = targets[1].s, e = targets[1].e,
                          playhead = playheadFrame(tl) } }
        end
        return applyEffect(effect, targets)
    end
    if group.only and group.only.clip then
        -- a clip effect without Pre/Post variants works on the selected clip
        -- itself, whichever apply button was used
        wanted[1] = group.only
    elseif group.only then
        for _, side in ipairs(which == "BOTH" and { "PRE", "POST" } or { which }) do
            local effect = {}
            for k, v in pairs(group.only) do effect[k] = v end
            effect.cat = side
            wanted[#wanted + 1] = effect
        end
    else
        local tr = (group.pre and group.pre.transition) and group.pre or (group.post and group.post.transition) and group.post
        if tr and which == "BOTH" then
            -- a transition is one piece: BOTH is a single one centred on the cut, not a Pre + a Post
            local effect = {}
            for k, v in pairs(tr) do effect[k] = v end
            effect.cat = "BOTH"
            wanted[1] = effect
        end
        if #wanted == 0 then
            if (which == "PRE"  or which == "BOTH") and group.pre  then wanted[#wanted + 1] = group.pre  end
            if (which == "POST" or which == "BOTH") and group.post then wanted[#wanted + 1] = group.post end
        end
    end
    if #wanted == 0 then return displayName(group.base) .. " has no " .. which:lower() .. " variant" end
    local tl = currentTimeline()
    if not tl then return "No timeline is open." end
    -- Capture the targets once: PRE can change Resolve's selection.
    local targets, err = targetsOverride, nil
    if not targets then
        targets, err = findTarget(tl, not (group.only and group.only.clip))
        if not targets then return err end
    end
    local parts = {}
    for _, effect in ipairs(wanted) do parts[#parts + 1] = applyEffect(effect, targets) end
    return table.concat(parts, "   |   ")
end

--------------------------------------------------------------------
-- Add-on modules (our own code, installed by the add-on's installer)
--------------------------------------------------------------------

local MODULES = {}
local function loadModules()
    MODULES = {}
    for _, entry in ipairs(listDir(MODULE_DIR .. "/*.hubmodule")) do
        local id = entry.name:match("^(.-)%.hubmodule$")
        if id and safeName(id) then
            local chunk = loadfile(MODULE_DIR .. "/" .. entry.name)
            local ok, mod = false, nil
            if chunk then ok, mod = pcall(chunk) end
            if ok and type(mod) == "table" and type(mod.build) == "function" then
                mod.id = id
                MODULES[#MODULES + 1] = mod
            end
        end
    end
    table.sort(MODULES, function(a, b) return (a.order or 100) < (b.order or 100) end)
end

--------------------------------------------------------------------
-- Startup data
--------------------------------------------------------------------

discoverPacks()
buildCatalogue()
rebuildBases()
loadFavourites()
loadModules()

--------------------------------------------------------------------
-- Interface
--------------------------------------------------------------------

local RED     = "#E0242B"
local RED_DIM = "rgba(224,36,43,0.34)"
local BG      = "#0B0B0D"
local PANEL   = "#141418"

-- Row visuals use padding, not margins: margins on QTreeWidget::item are not
-- added to the row height, so icons get clipped once the list scrolls.
local STYLE = [[
    QWidget { background-color: ]] .. BG .. [[; color: #EDEDED;
              font-family: "Inter","Segoe UI",sans-serif; font-size: 13px; }
    QLineEdit { background-color: ]] .. PANEL .. [[; border: 1px solid ]] .. RED_DIM .. [[;
                border-radius: 16px; padding: 10px 16px; color: #EDEDED; font-size: 14px; }
    QLineEdit:focus { border: 1px solid ]] .. RED .. [[; }
    QPushButton { background-color: ]] .. PANEL .. [[; border: 1px solid ]] .. RED_DIM .. [[;
                  border-radius: 12px; padding: 9px 12px;
                  color: #C9C9CF; font-weight: 600; letter-spacing: 1px; }
    QPushButton:hover   { border: 1px solid ]] .. RED .. [[; color: ]] .. RED .. [[; }
    QPushButton:pressed { background-color: #1D1D22; }
    QPushButton:disabled { border: 1px solid #26262C; color: #45454D; background-color: #121215; }
    QPushButton:checked { border: 1px solid ]] .. RED .. [[; color: ]] .. RED .. [[;
                          background-color: #1A1013; }
    QTreeWidget { background-color: ]] .. BG .. [[; border: none; outline: none;
                  show-decoration-selected: 0; }
    QTreeWidget::item { background-color: ]] .. PANEL .. [[;
                        border: 1px solid ]] .. RED_DIM .. [[; border-radius: 12px;
                        padding: 2px; color: ]] .. RED .. [[;
                        font-size: 15px; font-weight: 700; letter-spacing: 2px; }
    QTreeWidget::item:hover    { border: 1px solid ]] .. RED .. [[; background-color: #1A1013; }
    QTreeWidget::item:selected { border: 1px solid ]] .. RED .. [[; background-color: #251519;
                                 color: #FFFFFF; }
    QTreeWidget::branch { background-color: ]] .. BG .. [[; }
    QScrollBar:vertical { background: ]] .. BG .. [[; width: 10px; margin: 0; }
    QScrollBar::handle:vertical { background: #2C2C33; border-radius: 5px; min-height: 30px; }
    QScrollBar::handle:vertical:hover { background: ]] .. RED .. [[; }
    QScrollBar::add-line:vertical, QScrollBar::sub-line:vertical { height: 0; }
    QScrollBar::add-page:vertical, QScrollBar::sub-page:vertical { background: none; }
]]
local APPLY_STYLE = "font-size:15px; font-weight:800; letter-spacing:2px;"
local TAB_STYLE   = "font-size:13px; font-weight:800; letter-spacing:3px;"
-- Snap / compact layout (state and functions hang off Bins: the main chunk is at Lua's local limit).
Bins.L = { compact = false, pending = nil, file = HUB_DIR .. "/layout.txt",
            style = "font-size:11px; font-weight:700; letter-spacing:1px;" }
function Bins.L.minW() return Bins.L.compact and 360 or 700 end
function Bins.L.minH() return Bins.L.compact and 540 or 760 end
-- The snap buttons: three small icons on a slim row, right-aligned. The pictures are embedded here
-- (a Hub update replaces only this file) and written to UI\ once; without them the buttons fall
-- back to text. Created hidden, like the update bar, and shown once the window is up (a row
-- created visible left an empty, unpainted gap until the window was resized).
Bins.L.png = {
    left  = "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",
    right = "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",
    full  = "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",
    save  = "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",
    -- transparent: keeps the name of an ADD-ONS row without a cover in line with the others
    -- (full cover size: a row reserves only the picture's own size)
    coverblank = "iVBORw0KGgoAAAANSUhEUgAAAJgAAACYCAYAAAAYwiAhAAAAcElEQVR42u3BAQ0AAADCoPdPbQ8HFAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA/BhppwABkzBLogAAAABJRU5ErkJggg==",
}
function Bins.L.icon(name)
    local path = HUB_DIR .. "/UI/snap2_" .. name .. ".png"
    if not fileExists(path) then
        local text = Bins.L.png[name]:gsub("[^%w%+/]", "")
        local chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
        local index = {}
        for i = 1, 64 do index[chars:sub(i, i)] = i - 1 end
        local out, bits, nbits = {}, 0, 0
        for i = 1, #text do
            bits = bits * 64 + index[text:sub(i, i)]; nbits = nbits + 6
            if nbits >= 8 then
                nbits = nbits - 8
                local byte = math.floor(bits / 2 ^ nbits)
                out[#out + 1] = string.char(byte)
                bits = bits - byte * 2 ^ nbits
            end
        end
        writeAll(path, table.concat(out))
    end
    if fileExists(path) then return ui:Icon{ File = path } end
    return nil
end
function Bins.L.button(id, name, fallback, tip)
    local icon = Bins.L.icon(name)
    return ui:Button{ ID = id, ToolTip = tip, MinimumSize = { 40, 28 }, MaximumSize = { 54, 28 },
                      Icon = icon, IconSize = { 28, 22 }, Text = icon and "" or fallback, Flat = true,
                      StyleSheet = "QPushButton{border:none;background:transparent;} QPushButton:hover{background-color:rgba(224,36,43,0.22);border-radius:8px;}" }
end
-- Anything going wrong while building the snap controls must never stop the Hub opening:
-- on any error the row is replaced by an empty, hidden one and the feature stays off.
Bins.L.ok = pcall(function()
    Bins.L.row = { ID = "SnapRow", Weight = 0, Spacing = 6, MinimumSize = { 0, 30 },
        -- the small logo that replaces the big one in the column layout (created hidden, shown by apply)
        ui:Button{ ID = "LogoMini", Flat = true, Hidden = true, Weight = 0, Text = "",
                   MinimumSize = { 84, 30 }, MaximumSize = { 100, 30 }, IconSize = { 77, 30 },
                   StyleSheet = "border:none;background:transparent;" },
        ui:HGap(0, 1),
        ui:HGroup{ ID = "SnapSaveBox", Weight = 0, Hidden = true,
            Bins.L.button("SnapSave", "save", "SET", "Save the Hub's current size and position as your snap spot for this side. Press it again on the saved spot to go back to the default."),
        },
        Bins.L.button("SnapLeft",  "left",  "<",    "Shrink the Hub into a column on the left, over the Media Pool."),
        Bins.L.button("SnapRight", "right", ">",    "Shrink the Hub into a column on the right, over the Inspector."),
        Bins.L.button("SnapFull",  "full",  "FULL", "Back to the normal, larger Hub window."),
    }
    Bins.L.row.Hidden = true
end)
if not Bins.L.ok then
    Bins.L.row = { ID = "SnapRow", Weight = 0, MinimumSize = { 0, 1 }, Hidden = true }
end

-- Filters, two levels, all from the installed packs:
--   sections   ALL | EFFECTS | TEXT | CLIP FX | OVERLAYS | FAVS  (only those in use)
--   categories the chosen section's categories, four per row (hidden when a
--              section has just one); none picked = the whole section.
local SECTION_STYLE = "font-size:13px; font-weight:800; letter-spacing:2px;"
local FILTERS, SECTION_BUTTONS, SECTION_GROUP, SECTION_CATS = {}, {}, {}, {}

local function presentSections()
    local seen, list = {}, {}
    for _, cat in ipairs(CATEGORIES) do seen[sectionOf(cat)] = true end
    for _, s in ipairs(SECTION_ORDER) do if seen[s] then list[#list + 1] = s; seen[s] = nil end end
    for _, cat in ipairs(CATEGORIES) do
        local s = sectionOf(cat)
        if seen[s] then list[#list + 1] = s; seen[s] = nil end
    end
    return list
end

local function categoryRows(cats)
    local rows = {}
    for first = 1, #cats, 4 do
        local row = { Spacing = 6, Weight = 0, MinimumSize = { 0, 36 } }
        for i = first, math.min(first + 3, #cats) do
            row[#row + 1] = ui:Button{ ID = cats[i].id, Text = cats[i].label, Checkable = true }
        end
        rows[#rows + 1] = ui:HGroup(row)
    end
    return rows
end

local function filterRows()
    FILTERS, SECTION_BUTTONS, SECTION_GROUP, SECTION_CATS = {}, {}, {}, {}
    local sections = presentSections()
    local buttons = { { id = "SecAll", sec = "ALL", label = "ALL" } }
    for i, s in ipairs(sections) do buttons[#buttons + 1] = { id = "Sec" .. i, sec = s, label = s } end
    buttons[#buttons + 1] = { id = "SecFav", sec = "FAV", label = "FAVS" }
    local top = { ID = "SectionRow", Spacing = 6, Weight = 0, MinimumSize = { 0, 42 } }
    for _, b in ipairs(buttons) do
        SECTION_BUTTONS[#SECTION_BUTTONS + 1] = b
        top[#top + 1] = ui:Button{ ID = b.id, Text = b.label, Checkable = true, Checked = (b.sec == "ALL"),
                                   StyleSheet = SECTION_STYLE }
    end
    local groups = { ID = "FilterRows", Weight = 0, Spacing = 6 }
    for si, s in ipairs(sections) do
        local cats = {}
        for i, cat in ipairs(CATEGORIES) do
            if sectionOf(cat) == s then
                local f = { id = "FiltCat" .. i, cat = cat, label = cat, sec = s }
                cats[#cats + 1] = f; FILTERS[#FILTERS + 1] = f
            end
        end
        SECTION_GROUP[s], SECTION_CATS[s] = "SecCats" .. si, #cats
        local g = categoryRows(cats)
        g.ID, g.Weight, g.Spacing, g.Hidden = "SecCats" .. si, 0, 6, true
        groups[#groups + 1] = ui:VGroup(g)
    end
    return ui:VGroup{ Weight = 0, Spacing = 6, ui:HGroup(top), ui:VGroup(groups) }
end

-- Context handed to add-on modules: everything they may use, nothing more.
local win, itm
local ctx = {
    ui = ui, disp = disp,
    groups = function() return GROUPS end,
    bases = function() return BASES end,
    displayName = displayName,
    sectionOf = sectionOf,
    -- Add-on modules (Auto VFX...) call this once per cut: consecutive calls within a minute
    -- merge into ONE undo step, so UNDO takes back the whole run.
    applyEffect = function(effect, targets)
        local now = os.time()
        local merge = Bins.J.modLast and (now - Bins.J.modLast) < 60 and Bins.J.stack[#Bins.J.stack]
        Bins.J.begin(displayName(effect.name))
        local ok, res = pcall(applyEffect, effect, targets)
        local e = Bins.J.current
        Bins.J.current = nil
        Bins.J.modLast = now
        if e and (#e.clips > 0 or #e.comps > 0) then
            if merge and merge.module then
                for _, v in ipairs(e.clips) do merge.clips[#merge.clips + 1] = v end
                for _, v in ipairs(e.comps) do merge.comps[#merge.comps + 1] = v end
                merge.label = "automatic edit"
            else
                e.module = true
                Bins.J.stack[#Bins.J.stack + 1] = e
            end
        end
        if not ok then error(res, 0) end
        return res
    end,
    currentTimeline = currentTimeline,
    items = function() return itm end,
    window = function() return win end,
    setStatus = function(text) if itm then itm.Status.Text = text end end,
    colors = { red = RED, dim = RED_DIM, bg = BG, panel = PANEL },
}

local moduleSections = {}
for _, mod in ipairs(MODULES) do
    local ok, element = pcall(mod.build, ui, ctx)
    if ok and element then
        mod.sectionId = "ModSection_" .. mod.id:gsub("[^%w]", "_")
        mod.tabId = "ModTab_" .. mod.id:gsub("[^%w]", "_")
        moduleSections[#moduleSections + 1] = ui:VGroup{ ID = mod.sectionId, Weight = 1, Hidden = true, element }
    else
        mod.failed = true
    end
end

local tabRow = { Spacing = 6, Weight = 0, MinimumSize = { 0, 38 },
    ui:Button{ ID = "TabFx", Text = "LIBRARY", Checkable = true, Checked = true, StyleSheet = TAB_STYLE } }
for _, mod in ipairs(MODULES) do
    if not mod.failed then
        tabRow[#tabRow + 1] = ui:Button{ ID = mod.tabId, Text = (mod.title or mod.id):upper(), Checkable = true, StyleSheet = TAB_STYLE }
    end
end
tabRow[#tabRow + 1] = ui:Button{ ID = "TabStore", Text = "ADD-ONS && UPDATES", Checkable = true, StyleSheet = TAB_STYLE }

local effectsSection = ui:VGroup{
    ID = "FxSection", Weight = 1, Spacing = 6,
    ui:HGroup{ Weight = 0, Spacing = 6,
        ui:LineEdit{ ID = "Search", PlaceholderText = "Search effects...", Weight = 1,
                     MinimumSize = { 0, 40 }, Events = { TextChanged = true } },
        ui:Button{ ID = "PreviewToggle", Text = "PREVIEW ON", Checkable = true, Checked = true,
                   Weight = 0, MinimumSize = { 130, 40 }, ToolTip = "Show or hide the selected effect preview." },
    },
    filterRows(),
    -- IconSize is what drives row height, so it is set above the thumbnail size.
    ui:Tree{
        ID = "List", Weight = 1, MinimumSize = { 0, 220 },
        SortingEnabled = false, RootIsDecorated = false, ItemsExpandable = false,
        Alternating = false, HeaderHidden = true, Indentation = 0,
        IconSize = { 176, 99 }, UniformRowHeights = true, ColumnCount = 1,
        SelectionBehavior = "SelectRows",
        Events = { ItemClicked = true, ItemDoubleClicked = true, CurrentItemChanged = true },
    },
    ui:HGroup{ ID = "ApplyRow", Spacing = 8, Weight = 0, MinimumSize = { 0, 52 },
        ui:Button{ ID = "ApplyPre",  Text = "PRE",  MinimumSize = { 150, 48 }, StyleSheet = APPLY_STYLE },
        ui:Button{ ID = "ApplyBoth", Text = "BOTH", MinimumSize = { 180, 48 }, StyleSheet = APPLY_STYLE },
        ui:Button{ ID = "ApplyPost", Text = "POST", MinimumSize = { 150, 48 }, StyleSheet = APPLY_STYLE },
    },
    ui:HGroup{ Spacing = 6, Weight = 0, MinimumSize = { 0, 38 },
        ui:Button{ ID = "Undo",    Text = "UNDO", ToolTip = "Remove the effect the Hub just placed (only what the Hub added)." },
        ui:Button{ ID = "Fav",     Text = "FAVOURITE" },
        ui:Button{ ID = "Refresh", Text = "RESCAN", ToolTip = "Pick up newly installed packs and restore missing presets." },
    },
}

local storeSection = ui:VGroup{
    ID = "StoreSection", Weight = 1, Spacing = 8, Hidden = true,
    ui:Label{ ID = "StoreIntro", Weight = 0, Alignment = { AlignHCenter = true }, WordWrap = true,
              Text = "<span style='color:#C9C9CF;font-size:13px;'>Expand the Hub with more packs and add-ons.<br>"
                  .. "Anything you install shows up here as INSTALLED and in your LIBRARY.</span>" },
    ui:Tree{
        ID = "StoreList", Weight = 1, MinimumSize = { 0, 200 }, IconSize = { 76, 76 },
        -- one column, like the LIBRARY list: each row is a single card that follows the window width
        RootIsDecorated = false, HeaderHidden = true, Indentation = 0, ColumnCount = 1,
        SelectionBehavior = "SelectRows",
        Events = { ItemClicked = true, CurrentItemChanged = true, ItemDoubleClicked = true },
    },
    ui:Label{ ID = "StoreInfo", Weight = 0, MinimumSize = { 0, 60 }, WordWrap = true,
              Alignment = { AlignHCenter = true, AlignVCenter = true },
              StyleSheet = "color:#C9C9CF;font-size:13px;", Text = "Select a product to see what it adds." },
    ui:HGroup{ Spacing = 8, Weight = 0, MinimumSize = { 0, 52 },
        ui:Button{ ID = "StoreGet",   Text = "GET IT", MinimumSize = { 200, 48 }, StyleSheet = APPLY_STYLE },
        ui:Button{ ID = "StoreVisit", Text = "VISIT STORE", MinimumSize = { 200, 48 }, StyleSheet = APPLY_STYLE },
    },
    -- Hub updates
    ui:Label{ ID = "UpdateInfo", Weight = 0, MinimumSize = { 0, 44 }, WordWrap = true,
              Alignment = { AlignHCenter = true, AlignVCenter = true },
              StyleSheet = "color:#C9C9CF;font-size:13px;border-top:1px solid " .. RED_DIM .. ";padding-top:8px;",
              Text = "VFX HUB v" .. HUB_VERSION },
    ui:HGroup{ Spacing = 8, Weight = 0, MinimumSize = { 0, 44 },
        ui:Button{ ID = "UpdateCheck",   Text = "CHECK FOR UPDATES", MinimumSize = { 200, 40 } },
        ui:Button{ ID = "UpdateInstall", Text = "UPDATE", MinimumSize = { 200, 40 }, StyleSheet = APPLY_STYLE, Hidden = true },
    },
    -- Support: an email with the customer's setup filled in
    ui:HGroup{ Spacing = 8, Weight = 0, MinimumSize = { 0, 44 },
        ui:Button{ ID = "SupportMail", Text = "CONTACT SUPPORT", MinimumSize = { 200, 40 } },
    },
    ui:Label{ ID = "SupportHelp", Weight = 0, WordWrap = true, Hidden = true,
              Alignment = { AlignHCenter = true, AlignVCenter = true },
              StyleSheet = "color:#C9C9CF;font-size:13px;", Text = "" },
    ui:HGroup{ ID = "SupportRow", Spacing = 8, Weight = 0, MinimumSize = { 0, 44 }, Hidden = true,
        ui:Button{ ID = "SupportApp",   Text = "OPEN EMAIL APP", MinimumSize = { 160, 40 } },
        ui:Button{ ID = "SupportGmail", Text = "OPEN GMAIL", MinimumSize = { 160, 40 } },
        ui:Button{ ID = "SupportCopy",  Text = "COPY AGAIN", MinimumSize = { 160, 40 } },
    },
}

local logoAnimation = loadAnimation(LOGO_ANIM)
local rootGroup = { ID = "root", Spacing = 6, Weight = 1,
    logoAnimation and ui:Button{
        ID = "Logo", Flat = true, Weight = 0, MinimumSize = { 0, 76 }, MaximumSize = { 16777215, 76 },
        IconSize = { 179, 70 }, Icon = logoAnimation.frames[1], Text = "",
        StyleSheet = "border:none;background:transparent;",
    } or ui:Label{
        ID = "Logo", MinimumSize = { 0, 80 }, MaximumSize = { 16777215, 84 }, Weight = 0,
        Alignment = { AlignHCenter = true, AlignVCenter = true },
        Text = fileExists(LOGO)
            and ("<center><img src='" .. urlPath(LOGO) .. "' width='179' height='70'></center>")
            or  ("<center><span style='color:" .. RED ..
                 ";font-size:24px;font-weight:800;letter-spacing:6px;'>VFX HUB</span></center>"),
    },
    -- shown only when a newer Hub is available
    ui:HGroup{ ID = "UpdateBar", Weight = 0, Spacing = 8, Hidden = true, MinimumSize = { 0, 36 },
        ui:Label{ ID = "UpdateBarText", Weight = 1, Alignment = { AlignVCenter = true },
                  StyleSheet = "color:#FFFFFF;font-weight:700;letter-spacing:1px;", Text = "" },
        ui:Button{ ID = "UpdateBarGo", Text = "UPDATE", Weight = 0, MinimumSize = { 120, 32 } },
    },
    -- shown only when this Resolve can't place effects (older than 21.1, or the free version): why + what to do
    ui:Label{ ID = "ResolveWarn", Weight = 0, Hidden = true, WordWrap = true, MinimumSize = { 0, 48 },
              Alignment = { AlignHCenter = true, AlignVCenter = true },
              StyleSheet = "color:#FFFFFF;font-weight:700;background:" .. RED_DIM .. ";padding:6px;", Text = "" },
    ui:HGroup(Bins.L.row),
    ui:HGroup(tabRow),
    effectsSection,
}
for _, s in ipairs(moduleSections) do rootGroup[#rootGroup + 1] = s end
rootGroup[#rootGroup + 1] = storeSection
rootGroup[#rootGroup + 1] = ui:Label{
    ID = "Status", Weight = 0, MinimumSize = { 0, 20 }, Alignment = { AlignHCenter = true },
    StyleSheet = "color:#7A7A82; font-size:12px;", Text = #CATALOGUE .. " effects loaded",
}
rootGroup[#rootGroup + 1] = ui:Label{
    ID = "Footer", Weight = 0, MinimumSize = { 0, 18 }, MaximumSize = { 16777215, 22 },
    Alignment = { AlignHCenter = true },
    Text = "<center><span style='color:" .. RED ..
           ";font-weight:700;letter-spacing:3px;font-size:11px;'>VFX HUB v" .. HUB_VERSION .. "</span>" ..
           "<span style='color:#4A4A52;font-size:11px;'>&nbsp;&nbsp;|&nbsp;&nbsp;BY 2WINVISUALS</span></center>",
}

win = disp:AddWindow({
    ID = "Hub",
    WindowTitle = "VFX HUB [2WINVISUALS]",
    Geometry = { 200, 60, 700, 960 },
    MinimumSize = { 700, 760 },
    StyleSheet = STYLE,
    ui:VGroup(rootGroup),
})

itm = win:GetItems()
local tree = itm.List
-- a small base width: the one column stretches to fill the list, so it never needs a sideways scrollbar
tree.ColumnWidth[0] = 50

--------------------------------------------------------------------
-- Effects list
--------------------------------------------------------------------

local rowGroup, animatedRows = {}, {}
local previewAnimation, previewAnimationFrame = nil, nil
-- Tracked from the tree's own events: tree.CurrentItem hands back a function
-- rather than the item, and UIManager swallows errors inside handlers.
local selectedGroup = nil
local activeSection, activeCategory = "ALL", nil

-- The three apply buttons follow the selected effect (or, with nothing selected,
-- the active section): Pre/Post effects and 1-framers keep PRE / BOTH / POST;
-- titles and lyrics, overlays and clip FX get placements that suit them.
local LYRIC_CATS = { ["LYRIC EFFECTS"] = true, LYRICS = true }
local APPLY_SETS = {
    prepost = { { "PRE", "PRE" }, { "BOTH", "BOTH" }, { "POST", "POST" } },
    text    = { { "AT CLIP START", "START" }, { "AT PLAYHEAD", "PLAYHEAD" } },
    lyric   = { { "AT CLIP START", "START" }, { "AT PLAYHEAD", "PLAYHEAD" }, { "FIT TO CLIP", "FIT" } },
    overlay = { { "AT CLIP START", "START" }, { "ON CUT", "ONCUT" }, { "FULL CLIP", "FULL" } },
    clip    = { { "DUPLICATE + APPLY", "DUPLICATE" }, { "APPLY TO CLIP", "DIRECT" } },
    carrier = { { "APPLY ABOVE CLIP", "DUPLICATE" } },   -- always a new clip over the shot
}
local APPLY_SLOTS = { "ApplyPre", "ApplyBoth", "ApplyPost" }
local applyActions = { "PRE", "BOTH", "POST" }

local function placementMode(group)
    if group then
        if group.pre or group.post then return "prepost" end
        if group.only and group.only.carrier then return "carrier" end
        if group.only and group.only.clip then return "clip" end
        local sec = sectionOf(group.type)
        if sec == "TEXT" then return LYRIC_CATS[group.type] and "lyric" or "text" end
        if sec == "OVERLAYS" then return "overlay" end
        return "prepost"
    end
    if activeSection == "TEXT" then return LYRIC_CATS[activeCategory] and "lyric" or "text" end
    if activeSection == "OVERLAYS" then return "overlay" end
    if activeSection == "CLIP FX" then return "clip" end
    -- ALL / FAVS: if everything installed places the same way (a titles-only
    -- install, say), use that; a mixed library keeps PRE / BOTH / POST
    local only
    for _, g in ipairs(GROUPS) do
        local m = placementMode(g)
        if only and m ~= only then return "prepost" end
        only = m
    end
    return only or "prepost"
end

local function updateApplyButtons(group)
    local mode = placementMode(group)
    local set = APPLY_SETS[mode]
    -- a Pre/Post effect that ships only one side (e.g. the free pack's "Flash Pre"): grey out
    -- the side it doesn't have, and BOTH, instead of letting a click place half of what it says
    local has = { true, true, true }
    if mode == "prepost" and group and (group.pre or group.post) then
        has = { group.pre ~= nil, (group.pre ~= nil and group.post ~= nil), group.post ~= nil }
    end
    for i, id in ipairs(APPLY_SLOTS) do
        local a = set[i]
        applyActions[i] = (a and has[i]) and a[2] or nil
        if itm[id] then
            itm[id].Hidden = (a == nil)
            if a then itm[id].Text = a[1] end
            itm[id].Enabled = has[i]
        end
    end
end
local previewHeight = 0
local layoutPending = 0


-- RecalcLayout resets the window minimum to the layout's own (too small: the ADD-ONS page then
-- slid its text over the list), so the minimum we want goes back on after every relayout.
local function processLayout()
    if layoutPending > 0 then
        win:RecalcLayout(); layoutPending = layoutPending - 1
        if Bins.L.minNow then win.MinimumSize = Bins.L.minNow end
    end
end

local function fitPanels()
    local minimum = Bins.L.minH() + previewHeight
    -- the ADD-ONS page needs room for at least two products above its buttons (the column fits at its minimum)
    if itm.StoreSection and not itm.StoreSection.Hidden then
        if not Bins.L.compact then minimum = math.max(minimum, 800) end
        minimum = minimum + (Bins.L.infoExtra or 0)   -- a selected product's longer description
    end
    Bins.L.minNow = { Bins.L.minW(), minimum }
    win.MinimumSize = Bins.L.minNow
    local geometry = win.Geometry
    if geometry and geometry[4] < minimum then
        win.Geometry = { geometry[1], geometry[2], math.max(Bins.L.minW(), geometry[3]), minimum }
    end
    win:RecalcLayout()
    win.MinimumSize = Bins.L.minNow
    layoutPending = 20
end

local function matches(group, query)
    if query ~= "" and not displayName(group.base):lower():find(query, 1, true) then return false end
    if activeSection == "FAV" then return favourites[group.base] == true end
    if activeSection ~= "ALL" and sectionOf(group.type) ~= activeSection then return false end
    return activeCategory == nil or group.type == activeCategory
end

local function variantTag(group)
    if group.only then return "" end
    local bits = {}
    if group.pre  then bits[#bits + 1] = "PRE"  end
    if group.post then bits[#bits + 1] = "POST" end
    return "   " .. table.concat(bits, " / ")
end

local function populate()
    tree:Clear()
    rowGroup, animatedRows = {}, {}
    local query = itm.Search.Text:lower()
    local shown, ready = 0, 0
    for _, group in ipairs(GROUPS) do
        if matches(group, query) then
            local row = tree:NewItem()
            local star = favourites[group.base] and "*  " or ""
            local have = false
            for _, v in ipairs(variantsOf(group)) do
                if v.clip or v.kind == "media" or v.kind == "transition" or presetIndex[v.name:lower()]
                   or (v.pack and fileExists(v.pack.drbPath)) then have = true end
            end
            -- Rows are looked up by their text, so two packs showing the same name
            -- would pick each other: the later one carries its pack's name.
            local text = star .. displayName(group.base):upper() .. variantTag(group)
            if rowGroup[text] then text = text .. "   |   " .. group.pack.name:upper() end
            row.Text[0] = text
            row.ToolTip[0] = (have and "Ready to place" or "Preset file missing - reinstall this pack")
                             .. "  |  " .. group.pack.name
            if group.thumb then row.Icon[0] = ui:Icon({ File = group.thumb }) end
            row.SizeHint[0] = Bins.L.compact and { 50, 72 } or { 50, 116 }   -- height only: the width follows the list
            tree:AddTopLevelItem(row)
            rowGroup[row.Text[0]] = group
            if group.animation then animatedRows[#animatedRows + 1] = { row = row, animation = group.animation } end
            shown = shown + 1
            if have then ready = ready + 1 end
        end
    end
    if #PACKS == 0 then
        itm.Status.Text = "no packs installed yet - see the ADD-ONS tab"
    else
        itm.Status.Text = (shown == 0) and "no effects match"
            or (shown .. " of " .. #GROUPS .. " effects   |   " .. ready .. " ready to place")
    end
end

local function showPreview(group)
    local path = group and group.thumb
    if group then
        for _, v in ipairs(variantsOf(group)) do if not path and v.preview then path = v.preview end end
    end
    local visible = itm.PreviewToggle.Checked and path and fileExists(path) and not itm.FxSection.Hidden
    previewAnimation = visible and group.animation or nil
    previewAnimationFrame = nil
    if visible then
        if not itm.Preview then
            itm.FxSection:AddChild(ui:Button{ ID = "Preview", Weight = 0, Flat = true,
                MinimumSize = { 0, 112 }, MaximumSize = { 16777215, 112 }, IconSize = { 180, 101 },
                Text = "", ToolTip = "Reference preview of the selected effect",
                StyleSheet = "border:1px solid " .. RED_DIM .. ";border-radius:12px;background-color:" .. PANEL .. ";",
            }, "ApplyRow")
            itm = win:GetItems()
        end
        itm.Preview.Icon = previewAnimation and previewAnimation.frames[1] or ui:Icon{ File = path }
        itm.Preview:Show()
    elseif itm.Preview then
        itm.Preview:Hide()
        itm.FxSection:RemoveChild("Preview")
        itm = win:GetItems()
    end
    previewHeight = visible and 112 or 0
    itm.PreviewToggle.Text = itm.PreviewToggle.Checked and "PREVIEW ON" or "PREVIEW OFF"
    fitPanels()
    itm.Fav.Text = group and favourites[group.base] and "* FAVOURITED" or "FAVOURITE"
end

local animationClock = os.clock
pcall(function()
    local ffi = require("ffi")
    if ffi.os == "Windows" then
        ffi.cdef[[unsigned long long __stdcall GetTickCount64(void);]]
        local kernel = ffi.load("kernel32")
        animationClock = function() return tonumber(kernel.GetTickCount64()) / 1000 end
    else
        -- macOS / Linux: os.clock is CPU time and barely moves while the Hub idles,
        -- so previews would crawl; use the wall clock instead.
        ffi.cdef[[ typedef struct { long sec; int usec; } hub_timeval;
                   int gettimeofday(hub_timeval *tv, void *tz); ]]
        local tv = ffi.new("hub_timeval")
        if ffi.C.gettimeofday(tv, nil) == 0 then
            animationClock = function()
                ffi.C.gettimeofday(tv, nil)
                return tonumber(tv.sec) + tonumber(tv.usec) / 1e6
            end
        end
    end
end)
local logoStart, logoFrame = nil, 1
local function advanceAnimations()
    local now = animationClock()
    -- the header logo builds in once, then holds its last frame
    if logoAnimation and logoFrame < logoAnimation.count and itm.Logo then
        logoStart = logoStart or now
        local frame = math.min(logoAnimation.count, math.floor((now - logoStart) * logoAnimation.fps) + 1)
        if frame ~= logoFrame then
            itm.Logo.Icon = logoAnimation.frames[frame]; logoFrame = frame
            if Bins.L.compact and itm.LogoMini then itm.LogoMini.Icon = logoAnimation.frames[frame] end
        end
    end
    for _, entry in ipairs(animatedRows) do
        local a = entry.animation
        local frame = math.floor(now * a.fps) % a.count + 1
        if frame ~= entry.frame then entry.row.Icon[0] = a.frames[frame]; entry.frame = frame end
    end
    if previewAnimation and itm.Preview then
        local a = previewAnimation
        local frame = math.floor(now * a.fps) % a.count + 1
        if frame ~= previewAnimationFrame then itm.Preview.Icon = a.frames[frame]; previewAnimationFrame = frame end
    end
end

-- The usable area of the monitor the Hub is on, in the same units as win.Geometry: maximise the
-- window invisibly, read it back, restore it. Works the same on Windows and macOS.
function Bins.L.screen()
    local g = win.Geometry
    local m
    -- never leave the window invisible or maximised, whatever goes wrong in between
    local ok = pcall(function()
        -- let the window settle (macOS animates the zoom): stop once the size repeats
        local function settle(limit)
            local last, same = nil, 0
            for _ = 1, limit do
                disp:StepLoop(0.01); bmd.wait(0.03)
                local cur = win.Geometry
                local key = cur and table.concat(cur, ",")
                if key == last then same = same + 1 else same = 0 end
                last = key
                if same >= 3 then break end
            end
            return win.Geometry
        end
        win.WindowOpacity = 0
        win:ShowMaximized()
        m = settle(40)
        win:ShowNormal()
        settle(40)
    end)
    pcall(function() win:ShowNormal() end)
    pcall(function() win.Geometry = g end)
    pcall(function() win.WindowOpacity = 1 end)
    if ok and m and m[3] and m[3] >= 600 and m[4] >= 400 then return m end
    return nil
end

-- Tighter text and buttons in the column layout; the original sizes come straight back.
function Bins.L.dress()
    local c = Bins.L.compact
    local function put(id, style, minw, minh)
        local b = itm[id]
        if not b then return end
        if style then b.StyleSheet = style end
        if minw then b.MinimumSize = { minw, minh or 0 } end
    end
    local tab = c and "font-size:11px; font-weight:800; letter-spacing:1px;" or TAB_STYLE
    local sec = c and "font-size:11px; font-weight:800; letter-spacing:1px;" or SECTION_STYLE
    local app = c and "font-size:13px; font-weight:800; letter-spacing:1px;" or APPLY_STYLE
    put("TabFx", tab); put("TabStore", tab)
    for _, mod in ipairs(MODULES) do if not mod.failed then put(mod.tabId, tab) end end
    for _, b in ipairs(SECTION_BUTTONS) do put(b.id, sec) end
    put("ApplyPre", app, c and 70 or 150, 48); put("ApplyBoth", app, c and 70 or 180, 48); put("ApplyPost", app, c and 70 or 150, 48)
    if itm.List then itm.List.MinimumSize = { 0, c and 150 or 220 } end
    if itm.StoreList then
        -- ADD-ONS page: its full-size minimums made the column wider and squeezed the list under the info text
        itm.StoreList.MinimumSize = { 0, c and 110 or 200 }
        itm.StoreList.IconSize = c and { 50, 50 } or { 76, 76 }
        if Bins.populateStore and itm.StoreSection and not itm.StoreSection.Hidden then Bins.populateStore() end   -- row heights
    end
    if itm.StoreIntro then itm.StoreIntro.Hidden = c end
    if itm.StoreInfo then itm.StoreInfo.MinimumSize = { 0, c and 40 or 60 } end
    if itm.UpdateInfo then itm.UpdateInfo.MinimumSize = { 0, c and 36 or 44 } end
    put("StoreGet", app, c and 100 or 200, c and 40 or 48); put("StoreVisit", app, c and 100 or 200, c and 40 or 48)
    put("UpdateCheck", nil, c and 100 or 200, 40); put("UpdateInstall", nil, c and 100 or 200, 40)
    put("SupportMail", nil, c and 100 or 200, 40)
    put("SupportApp", nil, c and 90 or 160, 40); put("SupportGmail", nil, c and 90 or 160, 40); put("SupportCopy", nil, c and 90 or 160, 40)
end

-- A spot the customer set themselves: fractions of the usable screen, one per side.
Bins.L.customFile = HUB_DIR .. "/snap_custom.txt"
function Bins.L.loadCustom()
    local t = {}
    local data = readAll(Bins.L.customFile)
    if data then
        for side, a, b, c, d in data:gmatch("(%a+)%s+([%d%.%-]+)%s+([%d%.%-]+)%s+([%d%.%-]+)%s+([%d%.%-]+)") do
            if side == "LEFT" or side == "RIGHT" then t[side] = { tonumber(a), tonumber(b), tonumber(c), tonumber(d) } end
        end
    end
    return t
end
function Bins.L.storeCustom(t)
    local lines = {}
    for _, side in ipairs({ "LEFT", "RIGHT" }) do
        local v = t[side]
        if v then lines[#lines + 1] = string.format("%s %.5f %.5f %.5f %.5f", side, v[1], v[2], v[3], v[4]) end
    end
    if #lines == 0 then os.remove(Bins.L.customFile) else writeAll(Bins.L.customFile, table.concat(lines, "\n") .. "\n") end
end
function Bins.L.saveHere()
    local L = Bins.L
    if not L.compact then
        itm.Status.Text = "snap to the left or right first, set the size you like, then press this"
        return
    end
    local g = win.Geometry
    local m = L.screen()
    if not (m and g) then itm.Status.Text = "couldn't read the screen size"; return end
    local side = (g[1] + g[3] / 2 < m[1] + m[3] / 2) and "LEFT" or "RIGHT"
    local cur = { (g[1] - m[1]) / m[3], (g[2] - m[2]) / m[4], g[3] / m[3], g[4] / m[4] }
    local t = L.loadCustom()
    local same = t[side] ~= nil
    if same then for i = 1, 4 do if math.abs(t[side][i] - cur[i]) > 0.004 then same = false end end end
    if same then
        t[side] = nil
        itm.Status.Text = "back to the default " .. side:lower() .. " snap"
    else
        t[side] = cur
        itm.Status.Text = "saved as your " .. side:lower() .. " snap spot"
    end
    L.storeCustom(t)
end

function Bins.L.save(mode)
    local f = io.open(Bins.L.file, "w")
    if f then f:write(mode or ""); f:close() end
end

-- mode: "LEFT" | "RIGHT" (a column on that side) | "FULL" (the normal window)
function Bins.L.apply(mode, remember)
    local L = Bins.L
    local compact = (mode == "LEFT" or mode == "RIGHT")
    L.compact = compact
    if itm.Logo then itm.Logo.Hidden = compact end
    if itm.Footer then itm.Footer.Hidden = compact end
    if itm.LogoMini then
        if compact then
            local icon = logoAnimation and logoAnimation.frames[logoFrame]
                         or (fileExists(LOGO) and ui:Icon{ File = LOGO } or nil)
            if icon then itm.LogoMini.Icon = icon else itm.LogoMini.Text = "VFX HUB" end
        end
        itm.LogoMini.Hidden = not compact
    end
    if itm.SnapSaveBox then itm.SnapSaveBox.Hidden = not compact end
    tree.IconSize = compact and { 106, 60 } or { 176, 99 }
    tree.ColumnWidth[0] = 50
    Bins.L.dress()
    -- no preview panel in the column, so its toggle goes too and the search bar takes the width
    -- remembered from the clicks (the toggle starts ON); reading it back right after the window opens is not reliable
    if compact and not L.compactBefore then L.previewWas = (L.previewOn ~= false) end
    if compact then
        itm.PreviewToggle.Checked = false
    elseif L.compactBefore and L.previewWas ~= nil then
        itm.PreviewToggle.Checked = L.previewWas
    end
    itm.PreviewToggle.Hidden = compact
    L.compactBefore = compact
    showPreview(selectedGroup)   -- refreshes the preview + minimum size
    populate()
    local m = L.screen()
    local g = win.Geometry
    if compact and m then
        local w = math.min(600, math.max(L.minW(), math.floor(m[3] * 0.255)))
        local h = math.min(m[4], math.max(L.minH(), math.floor(m[4] * 0.61)))
        local x = (mode == "LEFT") and m[1] or (m[1] + m[3] - w)
        local y = m[2]
        local mine = L.loadCustom()[mode]
        if mine then   -- the spot the customer saved for this side
            w = math.max(L.minW(), math.floor(mine[3] * m[3]))
            h = math.min(m[4], math.max(L.minH(), math.floor(mine[4] * m[4])))
            x = math.max(m[1], math.min(m[1] + math.floor(mine[1] * m[3]), m[1] + m[3] - w))
            y = math.max(m[2], math.min(m[2] + math.floor(mine[2] * m[4]), m[2] + m[4] - h))
        end
        win.MinimumSize = { L.minW(), L.minH() }
        win.Geometry = { x, y, w, h }
        -- the layout may refuse to go as narrow as asked (bigger fonts, other OS): re-read the
        -- real width and keep the column on its side of the screen
        for _ = 1, 6 do disp:StepLoop(0.01); bmd.wait(0.02) end
        local real = win.Geometry
        if real and real[3] > w then
            local rx = (mode == "LEFT") and x or math.max(m[1], x + w - real[3])
            win.Geometry = { rx, y, real[3], real[4] }
        end
    elseif compact then
        win.Geometry = { g[1], g[2], L.minW(), L.minH() }
    else
        -- the normal window again, kept fully on the screen it is on
        local w, h = 700, 960
        local x, y = g[1], g[2]
        if m then
            h = math.max(L.minH(), math.min(h, m[4]))
            x = math.max(m[1], math.min(x, m[1] + m[3] - w))
            y = math.max(m[2], math.min(y, m[2] + m[4] - h))
        end
        win.Geometry = { x, y, w, h }
    end
    fitPanels()
    -- a column on the right keeps its right edge on the screen if a tab makes it wider
    L.right = (compact and mode == "RIGHT" and m) and (m[1] + m[3]) or nil
    L.lastW = win.Geometry and win.Geometry[3]
    -- the toggle's state only settles after the layout pass: refresh the preview + its label once more
    showPreview(selectedGroup)
    -- play the logo animation again for the new layout
    if logoAnimation then
        logoFrame, logoStart = 1, nil
        local first = logoAnimation.frames[1]
        if itm.Logo then itm.Logo.Icon = first end
        if compact and itm.LogoMini then itm.LogoMini.Icon = first end
    end
    if remember ~= false then L.save(mode) end
    local geo = win.Geometry
    return mode, geo
end

--------------------------------------------------------------------
-- Add-ons tab
--------------------------------------------------------------------

local storeRows, selectedProduct = {}, nil

-- Product covers (catalog column 6): each is downloaded once and kept beside the catalog
-- cache, named after the id + image file, so a new picture needs a new file name in the catalog.
function Bins.coverPath(product)
    local file = product.image and product.image:match("([%w%-_%.]+)$")
    if not (file and file:match("%.[pP][nN][gG]$") or file and file:match("%.[jJ][pP][eE]?[gG]$")) then return nil end
    return HUB_DIR .. "/cover_" .. product.id .. "_" .. file
end
function Bins.fetchCovers()
    for _, id in ipairs(STORE_ORDER) do
        local path = Bins.coverPath(STORE[id])
        if path and not fileExists(path) and download(STORE[id].image, path) then
            local head = (readAll(path) or ""):sub(1, 4)
            -- keep it only if it really is a PNG or JPEG (not an error page)
            if head ~= "\137PNG" and head:sub(1, 3) ~= "\255\216\255" then os.remove(path) end
        end
    end
end

local function populateStore()
    local list = itm.StoreList
    list:Clear()
    storeRows = {}
    Bins.L.infoExtra = 0   -- back to the short summary text below
    itm.StoreInfo.MinimumSize = { 0, Bins.L.compact and 40 or 60 }
    local owned, available, soon = 0, 0, 0
    -- available first, then coming soon, then what's installed
    for pass = 1, 3 do
        for _, id in ipairs(STORE_ORDER) do
            local product = STORE[id]
            local have = ownsProduct(product)
            local group = have and 3 or (product.soon and 2 or 1)
            if group == pass then
                local row = list:NewItem()
                -- status after the name, the way LIBRARY rows carry "PRE / POST"
                row.Text[0] = product.name:upper() .. "   "
                              .. (have and "INSTALLED" or (product.soon and "COMING SOON" or "GET IT  >"))
                row.ToolTip[0] = product.desc or ""
                local cover = Bins.coverPath(product)
                if cover and fileExists(cover) then row.Icon[0] = ui:Icon{ File = cover }
                else local blank = Bins.L.icon("coverblank"); if blank then row.Icon[0] = blank end end
                row.SizeHint[0] = Bins.L.compact and { 50, 58 } or { 50, 84 }
                list:AddTopLevelItem(row)
                storeRows[row.Text[0]] = product
                if have then owned = owned + 1 elseif product.soon then soon = soon + 1 else available = available + 1 end
            end
        end
    end
    itm.StoreInfo.Text = (available > 0
        and (available .. " add-on" .. (available == 1 and "" or "s") .. " available. Select one to learn more.")
        or  "You have everything currently available - check the store for new releases.")
        .. (soon > 0 and (" " .. soon .. " more coming soon.") or "")
end
Bins.populateStore = populateStore

local function openUrl(url)
    if not safeUrl(url) then return false end
    if package.config:sub(1, 1) == "\\" then
        os.execute('start "" "' .. url .. '"')
    else
        os.execute('open "' .. url .. '" || xdg-open "' .. url .. '"')
    end
    return true
end

--------------------------------------------------------------------
-- Events
--------------------------------------------------------------------

--------------------------------------------------------------------
-- Support email: the customer's setup and recent problems, ready to send
--------------------------------------------------------------------

local SUPPORT_EMAIL = "support@2winvisuals.com"
local recentProblems = {}          -- last few errors / failed applies, newest last
local function noteProblem(msg)
    msg = tostring(msg or ""):gsub("%s+", " ")
    if msg == "" then return end
    recentProblems[#recentProblems + 1] = os.date("%H:%M ") .. msg:sub(1, 200)
    if #recentProblems > 4 then table.remove(recentProblems, 1) end
end

local function supportInfo()
    local lines = { "--- setup (added by the Hub) ---", "Hub: v" .. HUB_VERSION }
    local okR, product = pcall(function() return resolve:GetProductName() .. " " .. resolve:GetVersionString() end)
    lines[#lines + 1] = "Resolve: " .. (okR and product or "unknown")
    local okF, ffi = pcall(require, "ffi")
    local os_ = okF and (ffi.os .. " " .. ffi.arch) or (package.config:sub(1, 1) == "\\" and "Windows" or "Mac/Linux")
    if okF and ffi.os == "OSX" then
        local p = io.popen("sw_vers -productVersion 2>/dev/null")
        if p then os_ = "macOS " .. (p:read("*l") or "") .. " " .. ffi.arch; p:close() end
    end
    lines[#lines + 1] = "System: " .. os_
    local packs = {}
    for _, p in ipairs(PACKS) do packs[#packs + 1] = p.name .. (p.version and (" " .. p.version) or "") end
    lines[#lines + 1] = "Packs: " .. (#packs > 0 and table.concat(packs, ", ") or "none")
    local mods = {}
    for _, m in ipairs(MODULES) do mods[#mods + 1] = m.title or m.id end
    lines[#lines + 1] = "Add-ons: " .. (#mods > 0 and table.concat(mods, ", ") or "none")
    local okT, tl = pcall(function()
        local p = resolve:GetProjectManager():GetCurrentProject(); local t = p and p:GetCurrentTimeline()
        return t and (t:GetSetting("timelineFrameRate") .. " fps, " .. t:GetSetting("timelineResolutionWidth") .. "x"
                      .. t:GetSetting("timelineResolutionHeight")) or "no timeline open"
    end)
    lines[#lines + 1] = "Timeline: " .. (okT and tl or "unknown")
    lines[#lines + 1] = "Recent problems: " .. (#recentProblems > 0 and "" or "none")
    for _, p in ipairs(recentProblems) do lines[#lines + 1] = "  " .. p end
    return table.concat(lines, "\n")
end

local function copyToClipboard(text)
    local okF, ffi = pcall(require, "ffi")
    if okF and ffi.os == "Windows" then
        return pcall(function()
            pcall(ffi.cdef, [[
                int __stdcall OpenClipboard(void*); int __stdcall EmptyClipboard(void); int __stdcall CloseClipboard(void);
                void* __stdcall SetClipboardData(unsigned int, void*);
                void* __stdcall GlobalAlloc(unsigned int, size_t); void* __stdcall GlobalLock(void*); int __stdcall GlobalUnlock(void*);
            ]])
            pcall(ffi.cdef, [[ int __stdcall MultiByteToWideChar(unsigned int, unsigned long, const char*, int, uint16_t*, int); ]])
            local user, kernel = ffi.load("user32"), ffi.load("kernel32")
            local text2 = text:gsub("\r?\n", "\r\n")
            local n = kernel.MultiByteToWideChar(65001, 0, text2, -1, nil, 0)
            local h = kernel.GlobalAlloc(2, n * 2)                -- GMEM_MOVEABLE
            local p = ffi.cast("uint16_t*", kernel.GlobalLock(h))
            kernel.MultiByteToWideChar(65001, 0, text2, -1, p, n)
            kernel.GlobalUnlock(h)
            assert(user.OpenClipboard(nil) ~= 0)
            user.EmptyClipboard(); user.SetClipboardData(13, h); user.CloseClipboard()   -- CF_UNICODETEXT
        end)
    end
    local p = io.popen("pbcopy", "w")
    if p then p:write(text); p:close(); return true end
    return false
end

-- Opens a mailto: or https: address with the system handler (no console window on Windows).
local function launch(url)
    local okF, ffi = pcall(require, "ffi")
    if okF and ffi.os == "Windows" then
        local ok = pcall(function()
            pcall(ffi.cdef, [[ void* __stdcall ShellExecuteW(void*, const uint16_t*, const uint16_t*, const uint16_t*, const uint16_t*, int); ]])
            pcall(ffi.cdef, [[ int __stdcall MultiByteToWideChar(unsigned int, unsigned long, const char*, int, uint16_t*, int); ]])
            local kernel = ffi.load("kernel32")
            local function wide(t)
                local n = kernel.MultiByteToWideChar(65001, 0, t, -1, nil, 0)
                local o = ffi.new("uint16_t[?]", n); kernel.MultiByteToWideChar(65001, 0, t, -1, o, n); return o
            end
            local r = ffi.load("shell32").ShellExecuteW(nil, wide("open"), wide(url), nil, nil, 1)
            assert(tonumber(ffi.cast("intptr_t", r)) > 32, "nothing opened it")
        end)
        return ok
    end
    local r = os.execute("open '" .. url:gsub("'", "%%27") .. "'")
    return r == 0 or r == true
end
local function mailEnc(s) return (s:gsub("\r?\n", "\r\n"):gsub("[^%w%-%._~]", function(c) return string.format("%%%02X", c:byte()) end)) end
local SUPPORT_SUBJECT = "VFX HUB [2WINVISUALS] support"
local SUPPORT_PROMPT = "Hi 2WINVISUALS, here's what happened (what you clicked, what you expected, what you saw):\n\n\n\n"
local function openMail(body)
    return launch("mailto:" .. SUPPORT_EMAIL .. "?subject=" .. mailEnc(SUPPORT_SUBJECT) .. "&body=" .. mailEnc(body))
end
local function openGmail(body)
    return launch("https://mail.google.com/mail/?view=cm&fs=1&to=" .. mailEnc(SUPPORT_EMAIL)
                  .. "&su=" .. mailEnc(SUPPORT_SUBJECT) .. "&body=" .. mailEnc(body))
end
ctx.noteProblem = noteProblem

-- UIManager discards errors raised inside a handler; report them instead.
local function guard(fn)
    return function(ev)
        Bins.lastUse = animationClock()   -- 1.9.19: any click/typing in the Hub wakes it from idle
        local ok, err = pcall(fn, ev)
        if not ok then itm.Status.Text = "error: " .. tostring(err); noteProblem(err) end
    end
end
ctx.guard = guard

local function setTab(which)
    itm.FxSection.Hidden = (which ~= "FX")
    itm.StoreSection.Hidden = (which ~= "STORE")
    itm.TabFx.Checked = (which == "FX")
    itm.TabStore.Checked = (which == "STORE")
    for _, mod in ipairs(MODULES) do
        if not mod.failed then
            itm[mod.sectionId].Hidden = (which ~= mod.id)
            itm[mod.tabId].Checked = (which == mod.id)
            if which == mod.id and mod.shown then pcall(mod.shown, ctx) end
        end
    end
    if which == "STORE" then populateStore() end
    showPreview(which == "FX" and selectedGroup or nil)
end

win.On.TabFx.Clicked = guard(function() setTab("FX") end)
win.On.TabStore.Clicked = guard(function() setTab("STORE") end)
for _, mod in ipairs(MODULES) do
    if not mod.failed then
        win.On[mod.tabId].Clicked = guard(function() setTab(mod.id) end)
    end
end

-- A category button toggles: clicking the active one goes back to the whole section.
local function setFilter(which)
    selectedGroup = nil
    showPreview(nil)
    activeCategory = (activeCategory ~= which) and which or nil
    for _, f in ipairs(FILTERS) do
        if itm[f.id] then itm[f.id].Checked = (f.cat == activeCategory) end
    end
    populate()
    updateApplyButtons(nil)
end

local function setSection(which)
    selectedGroup = nil
    showPreview(nil)
    activeSection, activeCategory = which, nil
    for _, b in ipairs(SECTION_BUTTONS) do
        if itm[b.id] then itm[b.id].Checked = (b.sec == which) end
    end
    for _, f in ipairs(FILTERS) do
        if itm[f.id] then itm[f.id].Checked = false end
    end
    for sec, id in pairs(SECTION_GROUP) do
        if itm[id] then itm[id].Hidden = not (sec == which and (SECTION_CATS[sec] or 0) > 1) end
    end
    populate()
    updateApplyButtons(nil)
    fitPanels()
end

local function wireFilters()
    for _, b in ipairs(SECTION_BUTTONS) do
        local sec = b.sec
        win.On[b.id].Clicked = guard(function() setSection(sec) end)
    end
    for _, f in ipairs(FILTERS) do
        local cat = f.cat
        win.On[f.id].Clicked = guard(function() setFilter(cat) end)
    end
end
wireFilters()

win.On.Search.TextChanged = guard(function()
    selectedGroup = nil
    showPreview(nil)
    populate()
end)

win.On.PreviewToggle.Clicked = guard(function()
    Bins.L.previewOn = itm.PreviewToggle.Checked   -- what the customer chose, for the snap layout
    showPreview(selectedGroup)
end)

-- The event carries the row that was acted on: the dependable way to know.
local function groupFromEvent(ev)
    local row = ev and ev.item
    if not row then
        local ok, cur = pcall(function() return tree:CurrentItem() end)
        if ok then row = cur end
    end
    if not row then return nil end
    local ok, key = pcall(function() return row.Text[0] end)
    if not ok then return nil end
    return rowGroup[key]
end

local function selectRow(ev)
    selectedGroup = groupFromEvent(ev)
    showPreview(selectedGroup)
    updateApplyButtons(selectedGroup)
end
win.On.List.CurrentItemChanged = guard(selectRow)
win.On.List.ItemClicked        = guard(selectRow)

-- The Hub needs DaVinci Resolve Studio 21.1 or newer (older versions lack API calls it uses; the free version
-- can't place the effects). Returns what to tell the customer, or nil when this Resolve is fine.
function Bins.resolveProblem(product, version)
    product, version = tostring(product or ""), tostring(version or "")
    if product ~= "" and not product:find("Studio", 1, true) then
        return "You're using the free version of DaVinci Resolve. VFX HUB needs DaVinci Resolve Studio.\n"
            .. "Every effect still works: drag it from Effects > 2WINVISUALS on the Edit page."
    end
    local major, minor = version:match("^(%d+)%.(%d+)")
    major, minor = tonumber(major), tonumber(minor)
    if major and (major < 21 or (major == 21 and minor < 1)) then
        return "You're using DaVinci Resolve " .. version:match("^%d+%.%d+[%.%d]*") .. ". VFX HUB needs Resolve 21.1 or newer.\n"
            .. "Update DaVinci Resolve (free update from blackmagicdesign.com), then open the Hub again."
    end
end

local function apply(which)
    if not selectedGroup then itm.Status.Text = "pick an effect first" return end
    itm.Status.Text = applyGroup(selectedGroup, which)
    if Bins.resolveWarn then itm.Status.Text = itm.Status.Text .. "  -  see the message at the top" end
    if tostring(itm.Status.Text):lower():find("fail") then noteProblem(displayName(selectedGroup.base) .. ": " .. itm.Status.Text) end
end

-- Double-click lays down the full pair (other kinds: their first placement).
win.On.List.ItemDoubleClicked = guard(function(ev)
    local group = groupFromEvent(ev)
    if group then
        selectedGroup = group
        showPreview(group)
        updateApplyButtons(group)
        itm.Status.Text = applyGroup(group, placementMode(group) == "prepost" and "BOTH" or applyActions[1])
        if tostring(itm.Status.Text):lower():find("fail") then noteProblem(displayName(group.base) .. ": " .. itm.Status.Text) end
    end
end)
win.On.ApplyPre.Clicked  = guard(function() if applyActions[1] then apply(applyActions[1]) end end)
win.On.ApplyBoth.Clicked = guard(function() if applyActions[2] then apply(applyActions[2]) end end)
win.On.ApplyPost.Clicked = guard(function() if applyActions[3] then apply(applyActions[3]) end end)

win.On.Undo.Clicked = guard(function()
    -- a UI placement afterwards ends the "merge Auto VFX runs" window
    Bins.J.modLast = nil
    local tl = currentTimeline()
    itm.Status.Text = Bins.J.undo(tl)
end)

win.On.Fav.Clicked = guard(function()
    if not selectedGroup then itm.Status.Text = "pick an effect first" return end
    local group = selectedGroup
    favourites[group.base] = not favourites[group.base] or nil
    saveFavourites()
    populate()
    showPreview(group)
end)

local function storeProductFromEvent(ev)
    local row = ev and ev.item
    if not row then return nil end
    local ok, key = pcall(function() return row.Text[0] end)
    return ok and storeRows[key] or nil
end
local function selectProduct(ev)
    local product = storeProductFromEvent(ev)
    if not product then return end
    selectedProduct = product
    local have = ownsProduct(product)
    itm.StoreInfo.Text = "<b>" .. product.name .. "</b><br>" .. (product.desc or "")
        .. (have and "<br><span style='color:#7A7A82;'>Installed</span>"
            or (product.soon and "<br><span style='color:#7A7A82;'>Coming soon</span>" or ""))
    itm.StoreGet.Text = have and "INSTALLED" or (product.soon and "COMING SOON" or "GET IT")
    -- tall enough for the name, the wrapped description and the status line (it was cut off);
    -- the extra height goes onto the window minimum so the list keeps its room
    local g = win.Geometry
    local width = math.max(200, (g and g[3] or 700) - 40)
    local lines = 1 + math.max(1, math.ceil(#(product.desc or "") * 7.5 / width)) + ((have or product.soon) and 1 or 0)
    local base = Bins.L.compact and 40 or 60
    local height = math.max(base, lines * 19 + 12)
    itm.StoreInfo.MinimumSize = { 0, height }
    Bins.L.infoExtra = height - base
    fitPanels()
end
function Bins.selectProduct(product)   -- self-test: select a product without a click
    for key, p in pairs(storeRows) do
        if p == product then selectProduct({ item = { Text = { [0] = key } } }) end
    end
end
win.On.StoreList.ItemClicked = guard(selectProduct)
win.On.StoreList.CurrentItemChanged = guard(selectProduct)
win.On.StoreList.ItemDoubleClicked = guard(function(ev)
    local product = storeProductFromEvent(ev)
    if product and not ownsProduct(product) and not product.soon and openUrl(product.url) then
        itm.Status.Text = "opening the store in your browser..."
    end
end)
win.On.StoreGet.Clicked = guard(function()
    if not selectedProduct then itm.Status.Text = "select a product first" return end
    if ownsProduct(selectedProduct) then itm.Status.Text = selectedProduct.name .. " is already installed" return end
    if selectedProduct.soon then itm.Status.Text = selectedProduct.name .. " is coming soon - stay tuned" return end
    if openUrl(selectedProduct.url) then itm.Status.Text = "opening the store in your browser..." end
end)
win.On.StoreVisit.Clicked = guard(function()
    if openUrl(STORE_HOME) then itm.Status.Text = "opening the store in your browser..." end
end)

--------------------------------------------------------------------
-- Updates UI
--------------------------------------------------------------------

local function esc(t) return (tostring(t or ""):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;")) end

local function showUpdateState()
    local u = update
    local notes = ""
    if u.release and #u.release.notes > 0 then
        local lines = {}
        for _, n in ipairs(u.release.notes) do lines[#lines + 1] = "&bull; " .. esc(n) end
        notes = "<br><span style='color:#9A9AA2;'>" .. table.concat(lines, "<br>") .. "</span>"
    end
    local text
    if u.state == "available" then
        text = "<b>Update available: v" .. esc(u.release.version) .. "</b>  (you have v" .. HUB_VERSION .. ")" .. notes
    elseif u.state == "current" then
        text = "You're up to date  (v" .. HUB_VERSION .. ")"
    elseif u.state == "offline" then
        text = "Couldn't check for updates - are you online?  (v" .. HUB_VERSION .. ")"
    elseif u.state == "installed" then
        text = "<b>Updated to v" .. esc(u.release.version) .. ".</b> Close the Hub and open it again to use the new version."
    elseif u.state == "failed" then
        text = "Update failed: " .. esc(u.error) .. "  (still on v" .. HUB_VERSION .. ")"
    else
        text = "VFX HUB v" .. HUB_VERSION
    end
    itm.UpdateInfo.Text = text
    itm.UpdateInstall.Hidden = (u.state ~= "available")
    itm.UpdateBar.Hidden = not (u.state == "available" or u.state == "installed")
    if u.state == "available" then
        itm.UpdateBarText.Text = "  Update available: v" .. u.release.version
        itm.UpdateBarGo.Hidden = false
    elseif u.state == "installed" then
        itm.UpdateBarText.Text = "  Updated to v" .. u.release.version .. " - reopen the Hub to use it"
        itm.UpdateBarGo.Hidden = true
    end
    win:RecalcLayout()
end

local function runUpdate()
    if update.state ~= "available" then return end
    itm.UpdateInfo.Text = "Downloading v" .. esc(update.release.version) .. "..."
    disp:StepLoop(0.01)
    local ok, err = installUpdate()
    if not ok then update.state = "failed"; update.error = err; noteProblem("update failed: " .. tostring(err)) end
    showUpdateState()
    itm.Status.Text = ok and ("updated to v" .. update.release.version .. " - reopen the Hub") or ("update failed: " .. err)
end

win.On.UpdateCheck.Clicked = guard(function()
    itm.UpdateInfo.Text = "Checking for updates..."
    disp:StepLoop(0.01)
    checkForUpdates()
    refreshCatalog()
    discoverPacks()
    pcall(Bins.fetchCovers)
    showUpdateState()
    populateStore()
end)
win.On.UpdateInstall.Clicked = guard(runUpdate)
local supportText = ""
win.On.SupportMail.Clicked = guard(function()
    supportText = SUPPORT_PROMPT .. supportInfo()
    local copied = copyToClipboard(supportText)
    itm.SupportHelp.Text = "<b>Email " .. SUPPORT_EMAIL .. "</b> from any email - Gmail, Proton, Outlook, iCloud...<br>"
        .. (copied and "Your setup is <b>copied</b>: paste it into the message (Ctrl+V / Cmd+V) and describe what happened."
                   or  "Describe what happened and include your Hub and Resolve versions.")
    itm.SupportHelp.Hidden = false; itm.SupportRow.Hidden = false
    itm.Status.Text = copied and "support info copied - paste it into an email to " .. SUPPORT_EMAIL or "email " .. SUPPORT_EMAIL
    win:RecalcLayout()
end)
win.On.SupportApp.Clicked = guard(function()
    itm.Status.Text = openMail(supportText) and "opening your email app..."
        or "no email app is set up - paste the copied info into an email to " .. SUPPORT_EMAIL
end)
win.On.SupportGmail.Clicked = guard(function()
    itm.Status.Text = openGmail(supportText) and "opening Gmail in your browser..." or "couldn't open the browser"
end)
win.On.SupportCopy.Clicked = guard(function()
    itm.Status.Text = copyToClipboard(supportText) and "support info copied again" or "couldn't copy"
end)
win.On.UpdateBarGo.Clicked = guard(runUpdate)

-- New categories from a newly installed pack get their buttons: into their
-- section's category group, with a new section button when the section is new.
local newFilterSerial = 0
local function addNewFilterButtons()
    local have = {}
    for _, f in ipairs(FILTERS) do have[f.cat] = true end
    local bySection, order = {}, {}
    for _, cat in ipairs(CATEGORIES) do
        if not have[cat] then
            local s = sectionOf(cat)
            if not bySection[s] then bySection[s] = {}; order[#order + 1] = s end
            newFilterSerial = newFilterSerial + 1
            local f = { id = "FiltNew" .. newFilterSerial, cat = cat, label = cat, sec = s }
            table.insert(bySection[s], f)
        end
    end
    if #order == 0 then return end
    local newButtons = {}
    for _, s in ipairs(order) do
        if not SECTION_GROUP[s] then
            newFilterSerial = newFilterSerial + 1
            local b = { id = "SecNew" .. newFilterSerial, sec = s, label = s }
            itm.SectionRow:AddChild(ui:Button{ ID = b.id, Text = b.label, Checkable = true, StyleSheet = SECTION_STYLE })
            table.insert(SECTION_BUTTONS, #SECTION_BUTTONS, b)   -- keep FAVS last
            newButtons[#newButtons + 1] = b
            SECTION_GROUP[s], SECTION_CATS[s] = "SecCatsNew" .. newFilterSerial, 0
            itm.FilterRows:AddChild(ui:VGroup{ ID = SECTION_GROUP[s], Weight = 0, Spacing = 6, Hidden = true })
            itm = win:GetItems()
        end
        for _, row in ipairs(categoryRows(bySection[s])) do itm[SECTION_GROUP[s]]:AddChild(row) end
        SECTION_CATS[s] = SECTION_CATS[s] + #bySection[s]
        for _, f in ipairs(bySection[s]) do FILTERS[#FILTERS + 1] = f end
    end
    itm = win:GetItems()
    for _, b in ipairs(newButtons) do
        local sec = b.sec
        win.On[b.id].Clicked = guard(function() setSection(sec) end)
    end
    for _, s in ipairs(order) do
        for _, f in ipairs(bySection[s]) do
            local cat = f.cat
            win.On[f.id].Clicked = guard(function() setFilter(cat) end)
        end
    end
end

local function rescan()
    discoverPacks()
    buildCatalogue()
    rebuildBases()
    addNewFilterButtons()
    local _, proj = currentTimeline()
    local message = "No project open"
    if proj then
        local moved = Bins.tidy(proj)
        message = moved > 0 and ("tidied " .. moved .. " old bin" .. (moved == 1 and "" or "s") .. " into '" .. Bins.HUB .. "'") or "ready"
    end
    refreshPresets()
    buildGroups()
    for _, mod in ipairs(MODULES) do
        if not mod.failed and mod.refresh then pcall(mod.refresh, ctx) end
    end
    selectedGroup = nil
    showPreview(nil)
    populate()
    updateApplyButtons(nil)
    if Bins.L.ok and Bins.L.dress then pcall(Bins.L.dress) end
    if not itm.StoreSection.Hidden then populateStore() end
    itm.Status.Text = itm.Status.Text .. " | " .. message
end
win.On.Refresh.Clicked = guard(rescan)
-- run from the main loop, not inside the click: the screen probe steps the UI loop itself
if Bins.L.ok then
    pcall(function()
        win.On.SnapLeft.Clicked  = guard(function() Bins.L.pending = "LEFT" end)
        win.On.SnapRight.Clicked = guard(function() Bins.L.pending = "RIGHT" end)
        win.On.SnapFull.Clicked  = guard(function() Bins.L.pending = "FULL" end)
        win.On.SnapSave.Clicked  = guard(function() Bins.L.pending = "SAVE" end)
    end)
end

local closed = false
win.On.Hub.Close = guard(function() closed = true; Bins.windowClosing = true; disp:ExitLoop() end)

for _, mod in ipairs(MODULES) do
    if not mod.failed and mod.wire then
        local ok, err = pcall(mod.wire, win, ctx)
        if not ok then mod.failed = true; itm.Status.Text = "add-on error: " .. tostring(err) end
    end
end

math.randomseed(os.time())
local startupProject = select(2, currentTimeline())
local startupMessage
if startupProject then
    local moved = Bins.tidy(startupProject)
    if moved > 0 then startupMessage = "tidied " .. moved .. " old bin" .. (moved == 1 and "" or "s") .. " into '" .. Bins.HUB .. "'" end
end
refreshPresets()
buildGroups()
for _, mod in ipairs(MODULES) do
    if not mod.failed and mod.refresh then pcall(mod.refresh, ctx) end
end
populate()
updateApplyButtons(nil)   -- now that the installed effects are known
if startupMessage then itm.Status.Text = itm.Status.Text .. " | " .. startupMessage end

-- Windows title-bar icon, scoped to this window only.
local function setTitleIcon(window, path)
    local ok, ffi = pcall(require, "ffi")
    if not ok or ffi.os ~= "Windows" or not fileExists(path) then return nil end
    ffi.cdef[[
        void* __stdcall FindWindowW(const uint16_t*, const uint16_t*);
        void* __stdcall LoadImageW(void*, const uint16_t*, unsigned int, int, int, unsigned int);
        intptr_t __stdcall SendMessageW(void*, unsigned int, uintptr_t, intptr_t);
        unsigned long __stdcall GetWindowThreadProcessId(void*, unsigned long*);
        void* __stdcall OpenProcess(unsigned long, int, unsigned long);
        int __stdcall QueryFullProcessImageNameW(void*, unsigned long, uint16_t*, unsigned long*);
        int __stdcall CloseHandle(void*);
        int __stdcall DestroyIcon(void*);
        int __stdcall IsWindow(void*);
        long __stdcall DwmSetWindowAttribute(void*, unsigned long, const void*, unsigned long);
    ]]
    pcall(function() ffi.cdef[[ int __stdcall MultiByteToWideChar(unsigned int, unsigned long, const char*, int, uint16_t*, int); ]] end)
    local user, kernel = ffi.load("user32"), ffi.load("kernel32")
    local function wide(text)
        local count = kernel.MultiByteToWideChar(65001, 0, text, -1, nil, 0)
        assert(count > 0, "Invalid icon path")
        local out = ffi.new("uint16_t[?]", count)
        assert(kernel.MultiByteToWideChar(65001, 0, text, -1, out, count) > 0)
        return out
    end
    local title = window.WindowTitle
    local uniqueTitle = title .. " " .. tostring({})
    window.WindowTitle = uniqueTitle
    local hwnd = user.FindWindowW(nil, wide(uniqueTitle))
    window.WindowTitle = title
    if hwnd == nil then return nil end
    local pid = ffi.new("unsigned long[1]")
    user.GetWindowThreadProcessId(hwnd, pid)
    local process = kernel.OpenProcess(4096, 0, pid[0])
    if process == nil then return nil end
    local executable, length = ffi.new("uint16_t[32768]"), ffi.new("unsigned long[1]", 32768)
    local queried = kernel.QueryFullProcessImageNameW(process, 0, executable, length)
    kernel.CloseHandle(process)
    if queried == 0 then return nil end
    local name = {}
    for i = 0, tonumber(length[0]) - 1 do name[#name + 1] = executable[i] < 128 and string.char(executable[i]) or "?" end
    local host = table.concat(name):lower():match("[^\\/]+$")
    if host ~= "resolve.exe" and host ~= "fuscript.exe" then return nil end
    local dwmOK, dwm = pcall(ffi.load, "dwmapi")
    if dwmOK then
        local dark = ffi.new("int[1]", 1)
        dwm.DwmSetWindowAttribute(hwnd, 20, dark, 4)
        local black = ffi.new("unsigned long[1]", 0x090909)
        local white = ffi.new("unsigned long[1]", 0xEEEEEE)
        dwm.DwmSetWindowAttribute(hwnd, 35, black, 4)
        dwm.DwmSetWindowAttribute(hwnd, 36, white, 4)
    end
    local handles = {}
    for kind = 0, 1 do
        local icon = user.LoadImageW(nil, wide(path), 1, kind == 0 and 24 or 48, kind == 0 and 24 or 48, 16)
        if icon ~= nil then
            local prior = user.SendMessageW(hwnd, 128, kind, ffi.cast("intptr_t", icon))
            handles[#handles + 1] = { icon = icon, kind = kind, prior = prior }
        end
    end
    if #handles == 0 then return nil end
    return function()
        for _, entry in ipairs(handles) do
            if user.IsWindow(hwnd) ~= 0 then user.SendMessageW(hwnd, 128, entry.kind, entry.prior) end
            user.DestroyIcon(entry.icon)
        end
    end
end

local cleanupIcon
win:Show()
fitPanels()
if Bins.L.ok then
    if pcall(function() itm.SnapRow.Hidden = false end) then fitPanels() end
end
for i = 1, 3 do disp:StepLoop(0.01) end
do
    local ok, cleanup = pcall(setTitleIcon, win, ICON)
    if ok and cleanup then cleanupIcon = cleanup end
end
-- Self-test hook for the build tools: a flag file closes the window after
-- a moment and records what loaded. Customers never have this file.
local selftest = HUB_DIR .. "/.selftest"
local selftestStart = fileExists(selftest) and os.clock() or nil
local selftestApply = ""
local selftestSpec = ""
-- reopen in the layout the customer last chose (not during self-tests)
if Bins.L.ok and not selftestStart then
    local saved = readAll(Bins.L.file)
    saved = saved and saved:match("^%s*(%a+)")
    if saved == "LEFT" or saved == "RIGHT" then Bins.L.pending = saved end
end
if selftestStart then
    -- Optional second line: "<effect base>|<timeline name>" applies that effect
    -- (Pre and Post) at the second clip's head on a scratch timeline.
    local f = io.open(selftest, "r")
    if f then f:read("*l"); local spec = f:read("*l"); f:close()
        selftestSpec = spec or ""
        -- "SNAP|LEFT" / "SNAP|RIGHT" / "SNAP|FULL": run the snap, stay open longer for a screenshot
        if (spec or ""):match("^SNAP|%a+") then
            Bins.L.queue = {}
            for word in spec:match("^SNAP|([%a,]+)"):gmatch("%a+") do Bins.L.queue[#Bins.L.queue + 1] = word end
            Bins.L.pending = table.remove(Bins.L.queue, 1); Bins.L.hold = 12
        end
        -- "BUTTONS|<effect base>": select that effect like a click and hold for a screenshot
        if (spec or ""):match("^BUTTONS|") then
            local b = spec:match("^BUTTONS|(.*)$")
            for _, g in ipairs(GROUPS) do
                if g.base == b then selectedGroup = g; pcall(showPreview, g); updateApplyButtons(g) end
            end
            Bins.L.hold = 8
        end
        -- optional third field: an apply action (PRE/BOTH/POST/START/PLAYHEAD/ONCUT/FULL/DUPLICATE/DIRECT)
        local base, tlName, action = (spec or ""):match("^(.-)|([^|]+)|?(.*)$")
        local _, proj = currentTimeline()
        if base and proj and tlName:match("^ZZ_") then
            for i = 1, proj:GetTimelineCount() do
                local t = proj:GetTimelineByIndex(i)
                if t:GetName() == tlName then proj:SetCurrentTimeline(t) end
            end
            local tl = currentTimeline()
            local clips = tl and tl:GetItemListInTrack("video", 1) or {}
            -- a real session re-reads the packs once the window is up (the startup loop);
            -- do the same so the self-test exercises effects pointing at older pack tables
            discoverPacks()
            local group
            for _, g in ipairs(GROUPS) do if g.base == base then group = g end end
            if base == "AUTO" then
                for _, m in ipairs(MODULES) do
                    if m.id == "auto-vfx" and m.selftest then
                        selftestApply = m.selftest(ctx, 99)
                        if action == "UNDO" then
                            local before = #(tl:GetItemListInTrack("video", 1) or {}) + #(tl:GetItemListInTrack("video", 2) or {}) + #(tl:GetItemListInTrack("video", 3) or {})
                            local msg = Bins.J.undo(tl)
                            selftestApply = selftestApply .. " || UNDO clips(v1-3) " .. before .. " -> "
                                .. (#(tl:GetItemListInTrack("video", 1) or {}) + #(tl:GetItemListInTrack("video", 2) or {}) + #(tl:GetItemListInTrack("video", 3) or {})) .. " (" .. msg .. ") stack=" .. Bins.J.count()
                        end
                    end
                end
            elseif group and clips[2] then
                local c = clips[2]
                local target = { { item = c, track = 1, s = math.floor(c:GetStart()), e = math.floor(c:GetEnd()) } }
                local U = { want = action and action:match("%+UNDO$") }
                if U.want then action = action:gsub("%+UNDO$", "") end
                U.ph = action and action:find("@PH", 1, true)
                if U.ph then action = action:gsub("@PH", "") end
                function U.census()
                    local n = 0
                    for tr = 1, tl:GetTrackCount("video") do
                        for _, it in ipairs(tl:GetItemListInTrack("video", tr) or {}) do
                            n = n + 1 + #(it:GetFusionCompNameList() or {}) * 100
                        end
                    end
                    return n
                end
                U.c0 = U.census()
                if action and action ~= "" then
                    selftestApply = action .. ": " .. applyGroup(group, action, (not U.ph) and target or nil)
                    if U.want then
                        U.c1 = U.census()
                        U.msg = Bins.J.undo(tl)
                        selftestApply = selftestApply .. " || UNDO census " .. U.c0 .. " -> " .. U.c1 .. " -> " .. U.census() .. " (" .. U.msg .. ")"
                    end
                else
                    for _, v in ipairs(variantsOf(group)) do
                        selftestApply = selftestApply .. applyEffect(v, target) .. " || "
                    end
                end
            else
                selftestApply = "selftest: group or clips missing"
            end
        end
    end
end
-- After a failed update the launcher restores the previous version.
if fileExists(CORE_DIR .. "/rolled_back.txt") then
    os.remove(CORE_DIR .. "/rolled_back.txt")
    itm.Status.Text = "the last update didn't start, so the previous version was restored"
end
-- Resolve too old or free: say so up front instead of PRE / POST quietly doing nothing.
-- Self-test "FAKERESOLVE|<product>|<version>" pretends to be another Resolve.
do
    local okP, product = pcall(function() return resolve:GetProductName() end)
    local okV, version = pcall(function() return resolve:GetVersionString() end)
    local fp, fv = selftestSpec:match("^FAKERESOLVE|(.-)|(.*)$")
    if fp then product, version, okP, okV = fp, fv, true, true; Bins.L.hold = 6 end
    Bins.resolveWarn = Bins.resolveProblem(okP and product, okV and version)
    if Bins.resolveWarn then
        itm.ResolveWarn.Text = Bins.resolveWarn; itm.ResolveWarn.Hidden = false
        pcall(function() win:RecalcLayout() end)
    end
end
local startupChecked = false
Bins.loop = {}   -- per Hub instance (Bins is local): never a global another Hub could overwrite
-- MAIN LOOP (1.9.16 freeze fix): Resolve's own event loop (disp:RunLoop) + a 15 ms timer for
-- the Hub's periodic work, instead of polling disp:StepLoop(0) + bmd.wait(0.01) ourselves. The polling loop
-- froze Resolve inside StepLoop about a second after an effect was placed (hang_log + 4 identical dumps).
Bins.loop.stop = function()
    if Bins.loop.timer then pcall(function() Bins.loop.timer:Stop() end) end
    pcall(function() disp:ExitLoop() end)
end
-- 1.9.18: under RunLoop the startup work (catalog, update check, saved layout) ran after the first paint and
-- the LIBRARY tab / ALL button opened unlit; light whatever is actually showing (state unchanged).
Bins.loop.relight = function()
    local tab = "FX"
    if itm.StoreSection and not itm.StoreSection.Hidden then tab = "STORE" end
    for _, mod in ipairs(MODULES) do
        if not mod.failed and itm[mod.sectionId] and not itm[mod.sectionId].Hidden then tab = mod.id end
    end
    local function set(b, on) if b then b.Checked = false; if on then b.Checked = true end end end
    set(itm.TabFx, tab == "FX"); set(itm.TabStore, tab == "STORE")
    for _, mod in ipairs(MODULES) do if not mod.failed then set(itm[mod.tabId], tab == mod.id) end end
    for _, b in ipairs(SECTION_BUTTONS) do set(itm[b.id], b.sec == activeSection) end
    for _, f in ipairs(FILTERS) do set(itm[f.id], f.cat == activeCategory) end
    if itm.PreviewToggle then set(itm.PreviewToggle, itm.PreviewToggle.Checked) end   -- same stale paint (text said ON, drawn off)
end
Bins.loop.hubTick = function()
        -- closed during StepLoop: the widgets are gone, and touching them errors ("index field 'Icon'"),
        -- which the launcher counts as a failed version and rolls back (seen 2026-10-24)
        if closed then Bins.loop.stop() return end
        if not startupChecked then
            -- once the window is showing: product list + update check (a second or two)
            startupChecked = true; Bins.loop.needLight = true
            pcall(function()
                refreshCatalog()
                discoverPacks()
                pcall(Bins.fetchCovers)
                checkForUpdates()
                showUpdateState()
                if selftestSpec == "UPDATE" then runUpdate() end
                if selftestSpec == "SUPPORT" then
                    noteProblem("selftest: sample problem")
                    selftestApply = "clipboard=" .. tostring(copyToClipboard(supportInfo())) .. " | "
                                    .. supportInfo():gsub("\n", " | ")
                end
            end)
        end
        pcall(processLayout)   -- layout and animations are cosmetic: an error there must not end the Hub
        if Bins.L.right then
            local g = win.Geometry
            if g and g[3] ~= Bins.L.lastW then
                Bins.L.lastW = g[3]
                if g[1] + g[3] > Bins.L.right then win.Geometry = { Bins.L.right - g[3], g[2], g[3], g[4] } end
            end
        end
        if Bins.L.pending then
            local mode = Bins.L.pending
            Bins.L.pending = nil; Bins.loop.needLight = true
            if mode == "SAVE" then
                guard(Bins.L.saveHere)()
            elseif selftestStart and mode == "WIDER" then   -- self-test only: pretend the customer dragged the edge
                local g = win.Geometry
                win.Geometry = { g[1], g[2], g[3] + 60, g[4] - 40 }
            elseif selftestStart and mode == "NARROW" then  -- self-test only: dragged in as far as it goes
                local g = win.Geometry
                win.Geometry = { g[1], g[2], Bins.L.minW(), g[4] }
            elseif selftestStart and mode == "PICK" then   -- self-test only: select the longest description
                local best
                for _, id in ipairs(STORE_ORDER) do
                    if not best or #(STORE[id].desc or "") > #(best.desc or "") then best = STORE[id] end
                end
                if best then guard(function() Bins.selectProduct(best) end)() end
            elseif selftestStart and mode == "SHORT" then   -- self-test only: dragged up as far as it goes
                local g = win.Geometry
                win.Geometry = { g[1], g[2], g[3], 1 }
                local mn = win.MinimumSize
                selftestApply = selftestApply .. "minsize=" .. tostring(mn and mn[1]) .. "x" .. tostring(mn and mn[2]) .. " "
            elseif selftestStart and (mode == "STORE" or mode == "AUTO") then
                guard(function() setTab(mode == "STORE" and "STORE" or "auto-vfx") end)()   -- self-test only
            else
                guard(function() Bins.L.apply(mode, not selftestStart) end)()
            end
            if selftestStart then
                local g = win.Geometry
                selftestApply = selftestApply .. mode .. " geometry=" .. table.concat(g, ",") .. " compact=" .. tostring(Bins.L.compact) .. " logoframe=" .. tostring(logoFrame) .. "/" .. tostring(logoAnimation and logoAnimation.count) .. " t=" .. string.format("%.2f", animationClock()) .. " was=" .. tostring(Bins.L.previewWas) .. " checked=" .. tostring(itm.PreviewToggle.Checked) .. " ; "
                if Bins.L.queue and #Bins.L.queue > 0 then Bins.L.pending = table.remove(Bins.L.queue, 1) end
            end
        end
        if closed then Bins.loop.stop() return end
        if Bins.loop.needLight then Bins.loop.needLight = false; pcall(Bins.loop.relight) end
        if not Bins.loop.idle then pcall(advanceAnimations) end
        if selftestStart and os.clock() - selftestStart > (Bins.L.hold or 2) then
            local f = io.open(HUB_DIR .. "/.selftest_result", "w")
            if f then
                local mods = {}
                for _, m in ipairs(MODULES) do mods[#mods + 1] = m.id .. (m.failed and "(failed)" or "") end
                local packs = {}
                for _, p in ipairs(PACKS) do packs[#packs + 1] = p.id end
                -- which apply buttons are live per Pre/Post effect (1 = enabled, 0 = greyed)
                local btns = {}
                for _, g in ipairs(GROUPS) do
                    if g.pre or g.post then
                        pcall(updateApplyButtons, g)
                        local s = ""
                        for _, id in ipairs(APPLY_SLOTS) do s = s .. ((itm[id] and itm[id].Enabled) and "1" or "0") end
                        btns[#btns + 1] = g.base .. "=" .. s
                    end
                end
                pcall(updateApplyButtons, nil)
                f:write("buttons=" .. table.concat(btns, ",") .. "\n")
                f:write("packs=" .. table.concat(packs, ",") .. "\neffects=" .. #CATALOGUE .. "\ngroups=" .. #GROUPS
                    .. "\ncategories=" .. table.concat(CATEGORIES, ",") .. "\nsections=" .. table.concat(presentSections(), ",")
                    .. "\nmodules=" .. table.concat(mods, ",")
                    .. "\nversion=" .. HUB_VERSION .. "\nupdate=" .. tostring(update.state)
                    .. (update.release and (" " .. update.release.version) or "") .. (update.error and (" " .. update.error) or "")
                    .. "\nupdateinfo=" .. tostring(itm.UpdateInfo.Text)
                    .. "\nstore=" .. #STORE_ORDER .. "\nstoreids=" .. table.concat(STORE_ORDER, ",") .. "\nstatus=" .. tostring(itm.Status.Text)
                    .. "\nsnaprow_hidden=" .. tostring(itm.SnapRow and itm.SnapRow.Hidden) .. " logoframe_end=" .. tostring(logoFrame) .. "/" .. tostring(logoAnimation and logoAnimation.count)
                    .. "\nresolvewarn=" .. tostring(Bins.resolveWarn):gsub("\n", " ")
                    .. "\napply=" .. selftestApply .. "\n")
                f:close()
            end
            os.remove(selftest)
            closed = true
            Bins.loop.stop()
        end
end
Bins.loop.timer = ui and ui.Timer and ui:Timer({ ID = "HubTick", Interval = 15, SingleShot = true })
if Bins.loop.timer then
    -- One tick at a time: the timer is stopped while a tick runs and started again after it, so a slow tick
    -- (busy Resolve) can never pile up timer events in front of clicks, Close or other scripts.
    disp.On.Timeout = function(ev)
        if closed then return end
        pcall(function() Bins.loop.timer:Stop() end)
        if not Bins.loop.busy then
            Bins.loop.busy = true
            local ok, err = pcall(Bins.loop.hubTick)
            Bins.loop.busy = false
        end
        -- 1.9.19: 20 s after the last click the Hub goes quiet (thumbnails hold, 2 ticks a second instead of ~60):
        -- Resolve froze with an idle Hub open during playback + render cache (17:02 dumps: a script thread spinning
        -- while Resolve's main thread waited); an idle Hub now barely talks to Resolve. A click wakes it.
        Bins.loop.idle = startupChecked and not Bins.L.pending and not Bins.loop.needLight and not selftestStart
                         and (animationClock() - (Bins.lastUse or 0)) > 20
        if Bins.loop.idle ~= Bins.loop.wasIdle then
            Bins.loop.wasIdle = Bins.loop.idle
            pcall(function() Bins.loop.timer.Interval = Bins.loop.idle and 500 or 15 end)
        end
        if not closed then pcall(function() Bins.loop.timer:Start() end) end
    end
    Bins.lastUse = animationClock()
    Bins.loop.timer:Start()
    -- Resolve closed with the Hub open: the loop errors on 'GetEvent'. End quietly, or the launcher counts
    -- a failed start (twice = it rolls this version back).
    Bins.loop.ok, Bins.loop.err = pcall(function() disp:RunLoop() end)
    if not Bins.loop.ok then
        if tostring(Bins.loop.err):find("'GetEvent'", 1, true) then return end
        error(Bins.loop.err, 0)
    end
    pcall(function() Bins.loop.timer:Stop() end)
else
    while not closed do
        disp:StepLoop(0)
        if not closed then Bins.loop.hubTick() end
        bmd.wait(0.01)
    end
end
if cleanupIcon then pcall(cleanupIcon) end
-- 1.9.19: never hide a window that is already closing. When Resolve quits with the Hub open it closes this window
-- itself, and a win:Hide() after that left Resolve.exe hanging forever (any UIManager script; tested 2026-12-15).
if not Bins.windowClosing then win:Hide() end
