# BladeHQ

BladeHQ is a self-hosted **web admin panel for Qbox** (`qbx_core` + `ox_inventory` + `oxmysql`). One resource, no extra
server, no extra ports, no extra database. It serves its own website from your FiveM HTTP port.

Tested against: qbx_core 1.23.0, ox_inventory 2.45.0, qbx_medical, qbx_vehiclekeys (optional), oxmysql, ox_lib.

## Features

- Players list and search (name, citizenid, license, Discord, Steam, IP), account profile with up to 5 characters,
  ban history, staff notes, alt-account detection (shared IP / hardware token / Discord / Steam)
- Character profile: info, money, job/gang, playtime (sessions + 30-day chart), combat stats, vehicles,
  properties, inventory, money log
- Leaderboards (richest, playtime, kills, K/D, deaths), cached for speed
- Vehicles viewer with trunk and glovebox contents
- Inventory viewer/editor (online through ox_inventory exports, offline through the database)
- Logs with filters and CSV export: money, combat, activity, chat, commands, item movement, vehicle spawns, admin
- Combat page: kill feed, per-player stats, top killers, most hunted
- Live map, live event feed, live player card, spectate and screenshot
- Admin actions (kick, ban, unban, warn, kill, revive, heal, armor, freeze, teleport, go to, bring, give/remove/edit
  items, set money, set job/gang, give/spawn/delete cars, wipe character) - all permission checked and audit logged
- Dashboard charts, flags review queue, in-game `/report` tickets, staff accounts with roles, TOTP 2FA,
  active sessions, Discord webhooks, resources page, announcements and restart countdown

## Install (4 steps)

1. Copy the folder into your `resources` directory. **Keep the folder name** (it is part of the URL).
2. Add `ensure blade_hq` to `server.cfg` **after** `ox_lib`, `oxmysql`, `qbx_core` and `ox_inventory`.
3. Open `config.lua` and at least change `Config.IpHashSalt` to any random text.
4. Start the server and open `http://SERVER_IP:30120/blade_hq/`.

Tables are created automatically on first start (`adminpanel_*`). On first start a one-time owner password is printed in the
server console. Log in as `owner` and you will be asked to choose a new password.

### Console commands (server console only)

| Command | What it does |
| --- | --- |
| `bladehq_adduser <name> <role>` | Create a staff account and print a one-time password |
| `bladehq_resetpw <name>` | Reset a password (also clears 2FA and sessions) |
| `bladehq_debug <table> [n]` | Print recent rows: playtime, sessions, money, combat, activity, flags |

## Roles and permissions

`owner`, `admin`, `moderator` and `support` are defined in `config.lua` (`Config.Roles`). Each role is a list of
permission keys (for example `action.ban`). The web UI hides what you cannot do, **and the server enforces it on every request**.
Change the lists freely; `'*'` means everything.

## Linking your in-game character

Some actions need your own character: **Go to, Bring, Spectate, Open inventory, Spawn car for yourself**.
Join the server, then in the panel go to **Staff** and use **Link** on your account to attach your online character.

## The live map image

The map is `web/img/gta-map.jpg`, with calibration in `Config.Map` (`MinX/MaxX/MinY/MaxY` are the game coordinates the image covers).
The default values match the bundled 4096x4096 satellite image. To use a different image, replace the file and adjust those four numbers
(markers look shifted? compare a landmark's game coordinates with where it appears). Without an image the panel falls back to a coordinate grid.

> Seller note: GTA V map artwork belongs to Rockstar Games. Do not include `gta-map.jpg` in a package you sell; ship the panel without it
> and let buyers add their own image (the grid fallback works out of the box).

## Shield (built-in protection)

Shield adds server-side checks and rules **on top of** your anticheat. It is not a replacement for a dedicated anticheat such as
WaveShield or FiveGuard: it cannot detect injected code, read memory or recognise cheat overlays.

What it does (all configurable in the panel under **Shield**; everything starts as "flag only"):

| Detection | How |
| --- | --- |
| Teleport / warp, on-foot speed hack | server compares positions every second (spawns, revives and admin teleports are ignored) |
| Godmode, impossible health/armor | server-side player state |
| Noclip / flying, invisible player | small client script reports what it sees |
| Entity spam, explosion bursts | server counts what each player creates |
| Blocked events, entity models, weapons, explosion types | your own block lists; blocked entities/weapons/explosions are cancelled |
| Shield client stopped, protected resource stopped, unknown client resource | heartbeat and resource list from the client script |

Each detection has **strikes** (how many reports inside a time window), and an **action**: log, flag, warn, kick or ban.
Staff roles in `Config.Shield.BypassRoles` (with a linked character) and players with the ace `blade_hq.shield.bypass` are never checked:

```
add_ace group.admin blade_hq.shield.bypass allow
```

Start with `flag`, watch the **Detections** list for a few days, and only then switch a detection to kick or ban.
Detections also appear in **Flags**, the notification bell, the live feed and Discord (`Config.Discord.Webhooks.shield`).

The **Heatmap** button on the Live view shows where players spent time (100 m cells, no identity stored).
**Watch wall** shows up to six players' screens at once (needs `screencapture` or `screenshot-basic`).

## Using the panel

- **Search anything:** `Ctrl+K` (or `Cmd+K`) opens the command palette: pages, players, quick actions.
- **Keyboard:** press `?` for the list. `g` then a letter jumps to a page (for example `g p` = Players, `g l` = Logs).
- **Sidebar:** collapse it with the button in the top bar (remembered per browser).
- **Notifications:** the bell shows new flags and reports. Pop-ups and the idle warning can be changed in **Settings**.
- **Settings:** theme, density (comfortable/compact), time zone (browser or UTC), password, 2FA, your sessions, in-game link.
- **Diagnostics** (Admin menu): database health, dependency states, table sizes and recent errors, useful when asking for support.

## Database

Nothing to set up. BladeHQ uses the connection you already gave `oxmysql` (`mysql_connection_string` in `server.cfg`) and creates its
own `adminpanel_*` tables on first start (and upgrades them automatically in later versions). The database user needs permission to
`CREATE` and `ALTER` tables. If your host does not allow that, import `install.sql` once by hand; the resource then only checks the version.

## Changing the interface (optional)

The ready-to-run build is in `web/`. Node.js is only needed if you want to change the interface: see `web-src/README.md`.

## Security notes

- Passwords are hashed with scrypt; session tokens are stored hashed; cookies are `HttpOnly; SameSite=Strict`; every
  state-changing request needs a CSRF token; login is rate limited with lockout; all SQL is parameterized; the web UI never uses `innerHTML`.
- **Use HTTPS.** Put Nginx or Caddy in front of the FiveM port and set `Config.TrustProxy = true` so the secure-cookie flag and real client IP work.
  Without HTTPS, passwords travel in plain text on the network.
- Restrict access with `Config.AllowedIPs` (empty list = everyone) and/or a firewall or VPN.
- Turn on 2FA per role with `Config.Require2FA`.
- The config is server-side only: webhook URLs are never sent to clients or shown in the panel.
- The only outbound calls are the Discord webhooks that you configure. There is no telemetry.

## FAQ / troubleshooting

**The page says "Loading..." forever.** Hard refresh (Ctrl+F5) or try a private window; an old cached page may be loaded.

**I lost the owner password.** Run `bladehq_resetpw owner` in the server console.

**Nothing appears in Players.** The list reads Qbox's `players` table. Create a character first.

**Playtime / money / combat is empty.** These are tracked from the moment the resource runs. Check the console for red errors and run
`bladehq_debug sessions`.

**Item changes from other scripts are not in the logs.** ox_inventory only runs hooks for player item moves, not for other scripts' `AddItem`.
Changes made from this panel are always logged.

**Give car says the garage is invalid.** Set `Config.DefaultGarage` to a garage name that exists in `qbx_garages` (default `pillboxgarage`).

**Screenshot says unavailable.** Install `screenshot-basic` (optional).

**Where are the Discord webhooks?** `Config.Discord.Webhooks` (admin, bans, money, flags, logins).

## Not included / limits

- No mute system (Qbox has none to hook into). Warnings are recorded and shown to the player.
- Player-to-player money transfers cannot be linked to the other player (no core event exists).
- Resource CPU/memory graphs are not available to scripts.
- Revives, arrests and purchases are only logged when they go through hookable events.

## License

See `LICENSE.txt` (single server, no redistribution).
