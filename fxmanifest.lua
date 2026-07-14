--[[
  OmniPanel — read-only server-intelligence agent
  SiloTek · https://silotek.dev · https://omnipanel.silotek.dev

  Streams live players, characters, economy, item/money/weapon transfers and
  deaths from your game server to your OmniPanel dashboard over a protected
  API key. Read-only by design: this resource never writes to your game
  database and never holds your database password.

  Install this resource in a folder named:  OmniPanel
  Then paste your panel credentials into credentials.lua (see the template).
]]

fx_version "cerulean"
game "common"

name "OmniPanel"
author "SiloTek <https://silotek.dev>"
description "OmniPanel agent — read-only telemetry (players, characters, economy, transfers, deaths) streamed securely to your OmniPanel dashboard. Never writes to your database."
version "1.0.1"
repository "https://silotek.dev/omnipanel"

server_scripts {
  "config.lua",
  "credentials.lua",
  "shared/death-causes.lua",
  "server/main.lua"
}

client_scripts {
  "config.lua",
  "shared/death-causes.lua",
  "client/main.lua"
}
