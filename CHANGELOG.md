# Changelog

## Unreleased
- **Shield**: built-in server-side detections (teleport, speed, godmode, health/armor, entity and explosion spam), client reports (noclip,
  invisible, stopped resources, unknown resources, heartbeat), block lists for events/entities/weapons/explosions, strikes and per-detection
  actions (log, flag, warn, kick, ban), a Shield page (overview, detections, rules, block lists) and database migration 6.
- Live map **heatmap** and a **Watch wall** (up to six players' screens at once).
- New permissions `shield.view` and `shield.manage`; `Config.Shield`; new webhook key `shield`.
- **New interface for every page**, replacing the classic one at `/blade_hq/` (React, TypeScript, strict CSP, no Node needed to run it).
  The old interface is kept in the repository under `legacy-web/` and is not shipped.
- One dialog system for confirmations, typed confirmations, forms, drawers and toasts. Failed requests show the server's message,
  and field errors appear next to the field.
- Collapsible sidebar, command palette (Ctrl+K), keyboard shortcuts (`?`, `g` + key), notifications bell for new flags/reports, idle warning,
  session-expired prompt, density and time zone settings.
- Dashboard ranges (24h/7d/30d), yesterday comparison and money trend; money history chart and weapon statistics on character pages;
  assign flags and reports to staff; log live tail; saved player filters; column chooser; item images from ox_inventory.
- Diagnostics page and client error reporting (`/api/diagnostics`, `/api/client-error`).
- API: error responses now include `code` (and `field` for form errors). New endpoints: `/api/staff/options`, `/api/flags/assign`,
  `/api/reports/assign`, `/api/character/money-series`, `/api/combat/weapons`, `/api/item-image`; `/api/logs` accepts `after_id`;
  `/api/dashboard` accepts `range`; `/api/config` returns `allPermissions`.
- Database migration 5 (flag assignment). `install.sql` is now the complete final schema.
- The GTA map image is no longer part of the sale package (add your own, see README).

- Renamed the product to **BladeHQ** and the resource folder to `blade_hq` (URL: `/blade_hq/`).
  Database tables keep the `adminpanel_` prefix, so existing staff accounts and logs carry over.
  Console commands are now `bladehq_debug`, `bladehq_adduser`, `bladehq_resetpw`; client events use the `blade_hq:` prefix.

## 1.0.0

- First release.
- Web panel: dashboard, players, characters, leaderboards, vehicles, inventory, logs with CSV export, combat, live map and feed,
  server and resources, flags, reports, staff management, settings.
- Tracking: playtime (crash-safe), money (with soft flags), combat (client reports validated on the server), activity,
  ox_inventory item movement, job/gang changes.
- Security: scrypt passwords, hashed session tokens, CSRF, rate limits, lockout, optional TOTP 2FA, strict CSP, audit log.
- Database migrations 1-4 (schema, heartbeat column, 2FA and identifiers, Qbox-compatible collation).
