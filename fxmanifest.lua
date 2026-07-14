--[[
  OmniPanel — read-only server-intelligence agent
  SiloTek · https://silotek.dev · https://omnipanel.silotek.dev

  Streams live players, characters, economy, item/money/weapon transfers and
  deaths from your RedM / VORP server to your OmniPanel panel over a protected
  API key. Read-only by design: this resource never writes to your game
  database and never holds your database password.

  Install this resource in a folder named:  OmniPanel
  Then paste your panel credentials into credentials.lua (see the template).
]]

fx_version "cerulean"
game "rdr3"
rdr3_warning "I acknowledge that this is a prerelease build of RedM, and I am aware my resources *will* become incompatible once RedM ships."

name "OmniPanel"
author "SiloTek <https://silotek.dev>"
description "OmniPanel agent — read-only RedM/VORP telemetry (players, characters, economy, transfers, deaths) streamed securely to your OmniPanel panel. Never writes to your database."
version "1.0.0"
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
