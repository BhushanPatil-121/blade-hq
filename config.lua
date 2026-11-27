Config = {}

-- The panel is served by the FiveM HTTP port (default 30120), no extra port needed:
--   http://SERVER_IP:30120/<resource folder name>/
Config.Debug = false

-- Set true ONLY if you run behind a reverse proxy (Nginx/Caddy) that sets X-Forwarded-For
-- and X-Forwarded-Proto. If false, those headers are ignored (they can be spoofed).
Config.TrustProxy = false

-- URL path the panel is served under. nil = '/<resource folder name>/'.
-- Only set this if your reverse proxy serves the panel under a different path (must end with '/').
Config.BasePath = nil

-- Optional IP allow list. Empty = everyone may open the panel.
Config.AllowedIPs = {
    -- '203.0.113.10',
}

-- Privacy mode: IPs are stored only as salted hashes. Change the salt once, before first use.
Config.PrivacyMode = true
Config.IpHashSalt = 'change-me-to-a-random-string'

-- Authentication ---------------------------------------------------------
Config.SessionHours = 12
Config.MaxLoginAttempts = 5      -- failed attempts (per IP or per username) before lockout
Config.LockoutMinutes = 15
Config.MinPasswordLength = 10
Config.TotpIssuer = 'BladeHQ'

-- Require TOTP 2FA per role. Staff of that role must set it up at their next login.
Config.Require2FA = {
    owner = false,
    admin = false,
    moderator = false,
    support = false,
}

-- On first start, if no staff accounts exist, this owner is created and a one-time
-- password is printed to the server console. A password change is forced on first login.
Config.FirstOwner = {
    Username = 'owner',
}

-- Rate limits (requests per window, per IP) -------------------------------
Config.RateLimit = {
    Login = { limit = 10, seconds = 60 },
    Api = { limit = 600, seconds = 60 },
    Static = { limit = 1200, seconds = 60 },
}

-- Permissions -------------------------------------------------------------
-- Every permission key the panel knows. Used to expand '*' for the owner.
Config.AllPermissions = {
    'players.view', 'players.notes', 'characters.view', 'money.view', 'leaderboards.view',
    'vehicles.view', 'inventory.view', 'inventory.edit', 'logs.view', 'combat.view',
    'live.view', 'live.spectate', 'live.watch', 'live.watch.multi', 'flags.manage', 'reports.manage',
    'action.kick', 'action.ban', 'action.kill', 'action.heal', 'action.freeze',
    'action.teleport', 'action.giveitem', 'action.removeitem', 'action.givecar',
    'action.spawncar', 'action.setmoney', 'action.setjob', 'action.announce',
    'server.resources', 'staff.manage', 'config.view', 'shield.view', 'shield.manage',
}

-- The server ALWAYS enforces these; the web UI only hides what you cannot do.
Config.Roles = {
    owner = { '*' },
    admin = {
        'players.view', 'players.notes', 'characters.view', 'money.view', 'leaderboards.view',
        'vehicles.view', 'inventory.view', 'inventory.edit', 'logs.view', 'combat.view',
        'live.view', 'live.spectate', 'live.watch', 'live.watch.multi', 'flags.manage', 'reports.manage',
        'action.kick', 'action.ban', 'action.kill', 'action.heal', 'action.freeze',
        'action.teleport', 'action.giveitem', 'action.removeitem', 'action.givecar',
        'action.spawncar', 'action.setmoney', 'action.setjob', 'action.announce',
        'config.view', 'shield.view', 'shield.manage',
    },
    moderator = {
        'players.view', 'players.notes', 'characters.view', 'leaderboards.view',
        'vehicles.view', 'inventory.view', 'logs.view', 'combat.view',
        'live.view', 'live.spectate', 'live.watch', 'flags.manage', 'reports.manage',
        'action.kick', 'action.ban', 'action.heal', 'action.freeze', 'action.teleport',
        'action.announce', 'shield.view',
    },
    support = {
        'players.view', 'players.notes', 'characters.view', 'live.view', 'reports.manage',
        'action.kick', 'action.heal', 'action.teleport',
    },
}

-- Discord webhooks (leave '' to disable). Only these URLs are ever called. -----
Config.Discord = {
    Webhooks = {
        admin = '',
        bans = '',
        money = '',
        flags = '',
        shield = '',                    -- Shield detections (falls back to the flags webhook when empty)
        logins = '',
    },
    BotName = 'BladeHQ',
}

-- Money / economy flags (soft, for review only) ------------------------------
Config.MoneyAlertThreshold = 250000
Config.RapidTransferCount = 5
Config.RapidTransferSeconds = 60
Config.NoReasonAlertAmount = 10000     -- money ADDED with no reason, at or above this amount
Config.NetWorthJump = {
    Amount = 500000,                   -- total gained inside the window
    Minutes = 10,
}

-- Combat tracking (client reports, server validates) ---------------------
Config.Combat = {
    LogDamage = false,                 -- store every PvP hit in the DB (can be large). Off by default.
    MaxDistance = 1500.0,              -- reports with a larger server-side distance are dropped
    MaxReportsPerSecond = 8,           -- per player; extra reports are dropped
    KillDistanceFlag = 300.0,          -- flag kills from further away than this
    HeadshotFlagMinKills = 10,         -- flag when kills >= this and headshot ratio >= below
    HeadshotFlagRatio = 0.8,
    DamageRateFlagHits = 60,           -- flag if one attacker lands this many hits in 10 seconds
}

-- Live watch: WebRTC video from a player's own game client to the admin's browser (Phase 0/1/2). -----
-- No microphone or in-game voice audio is ever captured by this feature (see README "Live watch").
Config.Stream = {
    -- STUN/TURN servers used only so the two sides can find a reachable network path (ICE). No video
    -- or audio passes through them in the STUN-only case; a TURN server (if you add one) can relay
    -- media when a direct/STUN path is not possible, so only use a TURN provider you trust.
    -- The public Google STUN server below is an external host; see the README before going live.
    IceServers = {
        { urls = 'stun:stun.l.google.com:19302' },
        -- { urls = 'turn:turn.example.com:3478', username = 'user', credential = 'pass' },
    },
}

-- Shield: built-in protection (server-side checks, event/entity/weapon/explosion rules, client heartbeat) ----
-- It adds a layer on top of an anticheat; it is NOT a replacement for a dedicated one.
-- Per-detection on/off, punishment and the block lists are edited in the panel (Shield page) and stored in the database.
-- Everything is "flag only" by default: nobody is kicked or banned until you choose that in the panel.
Config.Shield = {
    Enabled = true,
    SampleMs = 1000,                    -- how often player positions/health are checked
    GraceSeconds = 25,                  -- after joining, spawning, reviving or an admin teleport: movement checks pause
    BanHours = 0,                       -- length of bans issued by Shield (0 = permanent)
    TeleportDistanceFoot = 300.0,       -- metres moved in ONE sample on foot that counts as a teleport
    TeleportDistanceVehicle = 650.0,    -- same, inside a vehicle (planes are fast)
    MaxFootSpeed = 14.0,                -- metres per second on foot (sprinting is about 7)
    MaxHealth = 200,                    -- GTA health value (100 = dead); above this is impossible
    MaxArmor = 100,
    EntitySpamPer10s = 30,              -- entities created by one player in 10 seconds
    ExplosionsPer5s = 8,                -- explosions caused by one player in 5 seconds
    HeartbeatSeconds = 45,              -- no heartbeat from the client script for this long = it was stopped
    Heatmap = true,                     -- record where players spend time (100 m cells, no player identity stored)
    HeatmapRetentionDays = 30,
    -- Staff with these roles (and a linked in-game character) are never checked. Also: ace 'blade_hq.shield.bypass'.
    BypassRoles = { 'owner', 'admin', 'moderator' },
    BypassLicenses = {},                -- extra licenses that are never checked, e.g. 'license:abc...'
    -- Resources a client must not be able to stop (the client reports when one stops without the server doing it).
    WatchedResources = { 'blade_hq' },
}

-- Activity tracking
Config.Activity = {
    LogChat = true,
    LogCommands = true,
    LogItems = true,                   -- ox_inventory item movements (swapItems hook)
    IgnoredCommands = { 'login', 'register', 'password' }, -- arguments are never stored for these
}

-- Log retention in days (0 = keep forever). Cleanup runs daily. -------------
Config.LogRetentionDays = {
    money = 90,
    combat = 90,
    activity = 60,
    admin = 365,
    shield = 180,
    login_attempts = 30,
}

Config.Playtime = {
    AfkTrackingOptional = false,
}

-- Players / characters ------------------------------------------------------
Config.MaxCharacters = 5               -- characters shown per account (match your qbx_core slot setting)
Config.OfflineInventorySlots = 50      -- slot count used when editing OFFLINE inventories
Config.LeaderboardCacheSeconds = 45

-- Live map calibration ---------------------------------------------------------
-- Game coordinate extents covered by your map image. Calibrate with a known landmark if the
-- markers look shifted. Drop your own map image at web/img/gta-map.jpg (any size, same aspect).
Config.Map = {
    Image = 'img/gta-map.jpg',
    Width = 4096,
    Height = 4096,
    -- calibrated for the 4096x4096 satellite image in web/img/gta-map.jpg (0.33 px per game unit)
    MinX = -5688.0,
    MaxX = 6724.0,
    MinY = -4045.5,
    MaxY = 8366.7,
}
Config.LiveRefreshMs = 2000

-- Job colours on the live map (hex). Unlisted jobs use 'default'.
Config.JobColors = {
    police = '#3b82f6',
    ambulance = '#ef4444',
    mechanic = '#f59e0b',
    unemployed = '#9ca3af',
    default = '#10b981',
}

-- Admin actions ---------------------------------------------------------------
Config.DefaultGarage = 'pillboxgarage'  -- garage used for vehicles given from the panel (must exist in qbx_garages)
Config.ItemBlacklist = {}               -- item names that can never be given from the panel
Config.VehicleBlacklist = {}            -- vehicle model names that can never be spawned/given
Config.MaxGiveAmounts = {
    owner = { money = 100000000, item = 10000 },
    admin = { money = 1000000, item = 1000 },
    moderator = { money = 0, item = 10 },
    support = { money = 0, item = 0 },
}
Config.ProtectedResources = {           -- resources that cannot be stopped/restarted from the panel
    'oxmysql', 'ox_lib', 'ox_inventory', 'qbx_core', 'blade_hq', 'baseevents', 'chat',
    'sessionmanager', 'spawnmanager', 'mapmanager', 'hardcap',
}

-- Saved teleport locations shown in the panel
Config.SavedLocations = {
    { name = 'Legion Square', x = 195.17, y = -933.77, z = 30.69 },
    { name = 'Pillbox Hospital', x = 298.0, y = -584.0, z = 43.26 },
    { name = 'Mission Row PD', x = 441.2, y = -981.9, z = 30.69 },
    { name = 'LSIA Airport', x = -1037.0, y = -2737.0, z = 20.17 },
    { name = 'Sandy Shores', x = 1850.0, y = 3680.0, z = 34.0 },
    { name = 'Paleto Bay', x = -100.0, y = 6400.0, z = 31.5 },
}

-- In-game /report command
Config.Reports = {
    Command = 'report',
    CooldownSeconds = 30,
    MaxLength = 500,
}

Config.Locale = 'en'
