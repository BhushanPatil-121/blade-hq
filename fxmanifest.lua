fx_version 'cerulean'
game 'gta5'
lua54 'yes'

name 'blade_hq'
author 'Your Name'
description 'BladeHQ: self-hosted web admin panel for Qbox (qbx_core + ox_inventory + oxmysql)'
version '1.0.0'

dependencies {
    'oxmysql',
    'ox_lib',
    'qbx_core',
    'ox_inventory',
}

-- Config is server-only on purpose: it holds webhook URLs and must never reach clients.
server_scripts {
    '@oxmysql/lib/MySQL.lua',
    '@ox_lib/init.lua',
    '@qbx_core/modules/lib.lua',
    'config.lua',
    'locales/en.lua',
    'server/crypto.js',
    'server/utils.lua',
    'server/discord.lua',
    'server/http.lua',
    'server/auth.lua',
    'server/tracking/playtime.lua',
    'server/tracking/money.lua',
    'server/tracking/combat.lua',
    'server/tracking/activity.lua',
    'server/tracking/sessions_cleanup.lua',
    'server/shield.lua',
    'server/api/players.lua',
    'server/api/inventory.lua',
    'server/api/vehicles.lua',
    'server/api/leaderboards.lua',
    'server/api/logs.lua',
    'server/api/combat.lua',
    'server/api/live.lua',
    'server/api/server.lua',
    'server/api/extras.lua',
    'server/api/staff.lua',
    'server/api/analytics.lua',
    'server/api/diagnostics.lua',
    'server/api/shield.lua',
    'server/api/stream.lua',
    'server/actions/player.lua',
    'server/actions/economy.lua',
    'server/actions/vehicles.lua',
    'server/api/actions.lua',
    'server/main.lua',
}

client_scripts {
    'client/main.lua',
    'client/actions.lua',
    'client/shield.lua',
    'client/stream.lua',
}

-- Hidden NUI frame that renders the game view for the live-watch stream (Phase 0 proof of concept).
ui_page 'client/stream/index.html'

files {
    'client/stream/index.html',
    'client/stream/game_view.js',
    'client/stream/stream.js',
    'client/stream/mic_test.js', -- Phase 0b test only; not part of the shipped feature
}

-- Files that stay readable/editable by the buyer when the resource is escrowed.
escrow_ignore {
    'config.lua',
    'locales/*.lua',
    'install.sql',
    'README.md',
    'CHANGELOG.md',
    'LICENSE.txt',
    'web/**/*',
}
