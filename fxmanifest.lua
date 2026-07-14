--[[
  OmniPanel — read-only server-intelligence agent
  SiloTek · https://silotek.dev · https://omnipanel.silotek.dev

  A free, read-only telemetry agent for RedM (and FiveM-style) servers running
  the VORP framework. Streams live players, characters, economy, item/money/
  weapon transfers and deaths to your OmniPanel dashboard over a protected API
  key. Read-only by design: it never writes to your game database and never
  holds your database password.

  Not affiliated with or endorsed by Cfx.re, Rockstar Games or Take-Two.

  Install this resource in a folder named:  OmniPanel
  Then paste your panel credentials into credentials.lua (see the template).
]]

fx_version "cerulean"
game "rdr3"
rdr3_warning "I acknowledge that this is a prerelease build of RedM, and I am aware my resources *will* become incompatible once RedM ships."

name "OmniPanel"
author "SiloTek <https://silotek.dev>"
description "Free read-only RedM/VORP telemetry agent — streams players, characters, economy, transfers and deaths to your OmniPanel dashboard. Never writes to your database."
version "1.0.2"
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
