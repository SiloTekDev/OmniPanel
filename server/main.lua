local resourceName = GetCurrentResourceName()
local startedAt = os.time()
local pendingPlayerEvents = {}
local pendingTransactions = {}
local pendingDeaths = {}
local knownPlayers = {}
local knownWeapons = {}
local lastWeaponCacheAt = {}
local recentReceivedWeapons = {}
local recentDeathReports = {}
local cacheVorpWeaponsForPlayer = function() end
local getActiveCharacterPayload = function() return nil end
local vorpCore = nil
local remoteLogModules = {
  connections = true,
  transfers = true,
  deaths = true
}
local logModuleEnabled = function()
  return true
end

-- Basic logger used by every agent module.
local function log(message)
  print(("[OmniPanel] %s"):format(message))
end

-- Debug logger. Only prints when Config.Debug is enabled.
local function debugLog(message)
  if Config.Debug then
    log(message)
  end
end

-- Returns UTC ISO time. The panel converts this to the user's local timezone.
local function nowIso()
  return os.date("!%Y-%m-%dT%H:%M:%SZ")
end

-- Converts RedM/FiveM identifier strings into OmniPanel identifier objects.
local function normalizeIdentifier(identifier)
  local prefix, value = identifier:match("^([^:]+):(.+)$")

  if not prefix or not value then
    return {
      type = "OTHER",
      value = identifier
    }
  end

  local mappedTypes = {
    steam = "STEAM",
    license = "LICENSE",
    discord = "DISCORD",
    fivem = "FIVEM",
    live = "LIVE",
    xbl = "XBL",
    ip = "IP"
  }

  return {
    type = mappedTypes[prefix] or "OTHER",
    value = value
  }
end

-- Reads all identifiers for one connected player.
local function getPlayerIdentifierPayload(source)
  local identifiers = {}

  for _, identifier in ipairs(GetPlayerIdentifiers(source)) do
    identifiers[#identifiers + 1] = normalizeIdentifier(identifier)
  end

  return identifiers
end

-- Builds the compact player payload sent to OmniPanel.
local function getPlayerPayload(source)
  local numericSource = tonumber(source)

  if not numericSource then
    return nil
  end

  local payload = {
    source = numericSource,
    displayName = GetPlayerName(source),
    identifiers = getPlayerIdentifierPayload(source)
  }

  -- Attach the framework's active character so the panel links every log
  -- and session to the exact character instead of guessing by name.
  local character = getActiveCharacterPayload(numericSource)

  if character then
    payload.charIdentifier = character.id
    payload.charName = character.name
  end

  return payload
end

-- Stable identity key used to detect connect/disconnect across snapshots.
local function getPlayerIdentityKey(player)
  for _, identifier in ipairs(player.identifiers or {}) do
    if identifier.type == "STEAM" or identifier.type == "LICENSE" or identifier.type == "DISCORD" then
      return ("%s:%s"):format(identifier.type, identifier.value)
    end
  end

  return ("SOURCE:%s"):format(player.source)
end

-- Queues one connect/disconnect event. It is flushed later in batches.
local function queuePlayerEvent(eventType, player, reason)
  if not logModuleEnabled("connections") then
    return
  end

  pendingPlayerEvents[#pendingPlayerEvents + 1] = {
    type = eventType,
    source = player.source,
    displayName = player.displayName,
    identifiers = player.identifiers or {},
    reason = reason,
    occurredAt = nowIso()
  }
end

local credentialsWarned = false

-- Sends one POST request to the OmniPanel API with the agent key.
local function request(endpoint, payload, callback)
  local missingBaseUrl = not Config.ApiBaseUrl or Config.ApiBaseUrl == ""
  local missingKey = not Config.ApiKey or Config.ApiKey == "" or Config.ApiKey == "replace-with-server-api-key"

  if missingBaseUrl or missingKey then
    -- Warn once instead of on every heartbeat/snapshot to keep the console clean.
    if not credentialsWarned then
      credentialsWarned = true
      log("credentials.lua is not configured — set Config.ApiBaseUrl, Config.ServerId and Config.ApiKey from OmniPanel > Server > Setup, then restart this resource.")
    end
    return
  end

  local url = ("%s/%s"):format(Config.ApiBaseUrl, endpoint)
  local body = json.encode(payload or {})

  PerformHttpRequest(url, function(statusCode, responseBody)
    if statusCode < 200 or statusCode >= 300 then
      log(("POST %s failed with status %s at %s: %s"):format(endpoint, statusCode, url, responseBody or ""))
    else
      debugLog(("POST %s ok"):format(endpoint))
    end

    if callback then
      callback(statusCode, responseBody)
    end
  end, "POST", body, {
    ["Content-Type"] = "application/json",
    ["Authorization"] = ("Bearer %s"):format(Config.ApiKey)
  })
end

-- Checks local config and remote server settings to know if a log module is enabled.
logModuleEnabled = function(moduleName)
  if moduleName == "connections" and Config.EnableConnectionLogs == false then
    return false
  end

  if moduleName == "transfers" and Config.EnableTransferLogs == false then
    return false
  end

  if moduleName == "deaths" and Config.EnableDeathLogs == false then
    return false
  end

  return remoteLogModules[moduleName] ~= false
end

local sendPositions

-- Reads log module switches returned by heartbeat.
local function applyRemoteModules(responseBody)
  if not responseBody or responseBody == "" then
    return
  end

  local ok, decoded = pcall(json.decode, responseBody)

  if not ok or not decoded or not decoded.modules or not decoded.modules.logs then
    return
  end

  for key, value in pairs(decoded.modules.logs) do
    if remoteLogModules[key] ~= nil and type(value) == "boolean" then
      remoteLogModules[key] = value
    end
  end
end

-- Executes one-shot commands returned by heartbeat.
local function applyRemoteCommands(responseBody)
  if not responseBody or responseBody == "" then
    return
  end

  local ok, decoded = pcall(json.decode, responseBody)

  if not ok or not decoded or type(decoded.commands) ~= "table" then
    return
  end

  for _, command in ipairs(decoded.commands) do
    if command and command.type == "refresh_positions" and sendPositions then
      log("refresh_positions command received")
      sendPositions()
    end
  end
end

-- Sends heartbeat and receives remote module switches and one-shot commands from the panel.
local function sendHeartbeat()
  local payload = {
    playerCount = #GetPlayers(),
    maxPlayers = GetConvarInt("sv_maxclients", 32),
    resourceVersion = GetResourceMetadata(resourceName, "version", 0) or "1.0.0",
    frameworkVersion = Config.Framework,
    uptimeSeconds = os.time() - startedAt,
    payload = {
      resource = resourceName
    }
  }

  local function onHeartbeatResponse(_statusCode, responseBody)
    applyRemoteModules(responseBody)
    applyRemoteCommands(responseBody)
  end

  request("heartbeat", payload, onHeartbeatResponse)
end

-- Sends current online players and infers missing connect/disconnect events.
local function sendPlayerSnapshot()
  local players = {}
  local currentPlayers = {}
  local processed = 0

  for _, source in ipairs(GetPlayers()) do
    local player = getPlayerPayload(source)

    if player then
      players[#players + 1] = player
      currentPlayers[getPlayerIdentityKey(player)] = player
      cacheVorpWeaponsForPlayer(source)
    end

    -- Yield periodically so a full roster never stalls a single server frame.
    processed = processed + 1
    if processed % 25 == 0 then
      Wait(0)
    end
  end

  for key, player in pairs(currentPlayers) do
    if not knownPlayers[key] then
      queuePlayerEvent("CONNECTED", player)
    end
  end

  for key, player in pairs(knownPlayers) do
    if not currentPlayers[key] then
      queuePlayerEvent("DROPPED", player, "Snapshot missing")
    end
  end

  knownPlayers = currentPlayers

  local snapshotPayload = {
    players = players
  }

  local function onPlayerSnapshotResponse(statusCode, responseBody)
    if statusCode >= 200 and statusCode < 300 and responseBody and responseBody ~= "" then
      -- Snapshots run more often than heartbeats, so panel commands
      -- (e.g. refresh_positions) are picked up here too for lower latency.
      applyRemoteCommands(responseBody)

      local ok, decoded = pcall(json.decode, responseBody)

      if ok and decoded and decoded.skippedPlayers and decoded.skippedPlayers > 0 then
        log(("players/snapshot synced with %s skipped invalid players"):format(decoded.skippedPlayers))
      end

      if ok and decoded and decoded.failedPlayers and decoded.failedPlayers > 0 then
        log(("players/snapshot synced with %s failed players"):format(decoded.failedPlayers))

        for _, failure in ipairs(decoded.failures or {}) do
          log(("players/snapshot failure source=%s error=%s"):format(failure.source or "n/a", failure.error or "n/a"))
        end
      end
    end
  end

  request("players/snapshot", snapshotPayload, onPlayerSnapshotResponse)
end

-- Sends positions only when the panel explicitly requests a refresh.
sendPositions = function()
  local positions = {}
  local capturedAt = nowIso()

  for _, source in ipairs(GetPlayers()) do
    local ped = GetPlayerPed(source)

    if ped and ped ~= 0 then
      local coords = GetEntityCoords(ped)
      local heading = GetEntityHeading(ped)

      positions[#positions + 1] = {
        source = tonumber(source),
        x = coords.x,
        y = coords.y,
        z = coords.z,
        heading = heading,
        capturedAt = capturedAt
      }
    end
  end

  if #positions > 0 then
    request("positions", {
      positions = positions
    })
  end
end

-- Sends queued connect/disconnect events to OmniPanel.
local function flushPlayerEvents()
  if not logModuleEnabled("connections") then
    pendingPlayerEvents = {}
    return
  end

  if #pendingPlayerEvents == 0 then
    return
  end

  local events = pendingPlayerEvents
  pendingPlayerEvents = {}

  local payload = {
    events = events
  }

  local function onPlayerEventsResponse(statusCode, responseBody)
    if statusCode >= 200 and statusCode < 300 and responseBody and responseBody ~= "" then
      local ok, decoded = pcall(json.decode, responseBody)

      if ok and decoded and decoded.skippedEvents and decoded.skippedEvents > 0 then
        log(("players/events synced with %s skipped invalid events"):format(decoded.skippedEvents))
      end

      if ok and decoded and decoded.failedEvents and decoded.failedEvents > 0 then
        log(("players/events synced with %s failed events"):format(decoded.failedEvents))

        for _, failure in ipairs(decoded.failures or {}) do
          log(("players/events failure source=%s type=%s error=%s"):format(failure.source or "n/a", failure.type or "n/a", failure.error or "n/a"))
        end
      end
    end
  end

  request("players/events", payload, onPlayerEventsResponse)
end

-- Queues item/weapon/money/gold transfer logs. It stores player payloads too.
local function queueTransaction(transactionType, source, target, amount, metadata, status)
  if not logModuleEnabled("transfers") then
    return
  end

  local numericSource = tonumber(source)
  local numericTarget = tonumber(target)

  if not numericSource then
    return
  end

  local sourcePlayer = getPlayerPayload(numericSource)
  local targetPlayer = numericTarget and getPlayerPayload(numericTarget) or nil

  pendingTransactions[#pendingTransactions + 1] = {
    type = transactionType,
    status = status or "OBSERVED",
    source = numericSource,
    target = numericTarget,
    amount = tonumber(amount) or 0,
    itemId = metadata and metadata.itemId or nil,
    itemName = metadata and metadata.itemName or nil,
    itemLabel = metadata and metadata.itemLabel or nil,
    sourcePlayer = sourcePlayer,
    targetPlayer = targetPlayer,
    metadata = metadata,
    occurredAt = nowIso()
  }
end

-- Read-only database helper used by VORP module adapters.
local function querySingleAwait(query, params)
  if not MySQL or not MySQL.single or not MySQL.single.await then
    return nil
  end

  local ok, result = pcall(function()
    return MySQL.single.await(query, params)
  end)

  if not ok then
    debugLog(("item lookup query failed: %s"):format(result or "unknown error"))
    return nil
  end

  return result
end

-- Gets VORP Core object without modifying VORP.
local function getVorpCore()
  if vorpCore then
    return vorpCore
  end

  if GetResourceState("vorp_core") ~= "started" then
    return nil
  end

  local ok, core = pcall(function()
    return exports.vorp_core:GetCore()
  end)

  if not ok or not core then
    return nil
  end

  vorpCore = core

  return vorpCore
end

-- Reads currently selected VORP character for one online source.
local function getVorpUsedCharacter(source)
  local core = getVorpCore()

  if not core or not core.getUser then
    return nil
  end

  local ok, user = pcall(core.getUser, tonumber(source))

  if not ok or not user then
    return nil
  end

  return user.getUsedCharacter
end

-- Reads VORP account identifier from the currently selected character.
local function getVorpIdentifier(source)
  local character = getVorpUsedCharacter(source)

  if not character then
    return nil
  end

  return character.identifier
end

-- Reads VORP charidentifier. This links server source to VORP character rows.
local function getVorpCharIdentifier(source)
  local character = getVorpUsedCharacter(source)

  if not character then
    return nil
  end

  return character.charIdentifier
end

-- Reads the active character (id + name) for player payloads.
getActiveCharacterPayload = function(source)
  local character = getVorpUsedCharacter(source)

  if not character or not character.charIdentifier then
    return nil
  end

  local name = nil
  local firstName = character.firstname
  local lastName = character.lastname

  if firstName and firstName ~= "" then
    name = tostring(firstName)

    if lastName and lastName ~= "" then
      name = name .. " " .. tostring(lastName)
    end
  end

  return {
    id = tostring(character.charIdentifier),
    name = name
  }
end

-- Normalizes item lookup data into the transfer payload shape.
local function transactionItemPayload(itemId, item)
  return {
    itemId = tostring(itemId),
    itemName = item and item.name and tostring(item.name) or nil,
    itemLabel = item and item.label and tostring(item.label) or nil
  }
end

-- Tries VORP inventory exports for item name/label before using database fallback.
local function lookupVorpInventoryExportItem(inventoryResource, source, itemId)
  local numericItemId = tonumber(itemId) or itemId

  local ok, item = pcall(function()
    return exports[inventoryResource]:getItemById(source, numericItemId)
  end)

  if ok and type(item) == "table" then
    return item
  end

  ok, item = pcall(function()
    return exports[inventoryResource]:getItemByMainId(source, numericItemId)
  end)

  if ok and type(item) == "table" then
    return item
  end

  ok, item = pcall(function()
    return exports[inventoryResource]:getUserInventoryItems(source)
  end)

  if ok and type(item) == "table" then
    for _, inventoryItem in pairs(item) do
      if tostring(inventoryItem.id) == tostring(itemId) then
        return inventoryItem
      end
    end
  elseif not ok then
    debugLog(("VORP inventory export lookup failed: %s"):format(item or "unknown error"))
  end

  return nil
end

-- Resolves a VORP item id to name/label for transfer logs.
local function lookupVorpInventoryItem(source, itemId)
  local itemIdText = tostring(itemId)
  local inventoryResource = Config.VorpInventoryResource or "vorp_inventory"

  if GetResourceState(inventoryResource) == "started" then
    local item = lookupVorpInventoryExportItem(inventoryResource, source, itemId)

    if item then
      return transactionItemPayload(itemIdText, item)
    end
  end

  local row = querySingleAwait([[
    SELECT
      ci.item_name AS itemName,
      i.label AS itemLabel
    FROM character_inventories ci
    LEFT JOIN items_crafted ic ON ic.id = ci.item_crafted_id
    LEFT JOIN items i ON i.item = ci.item_name OR i.id = ic.item_id
    WHERE ci.item_crafted_id = ?
    LIMIT 1
  ]], { itemId })

  if not row then
    return {
      itemId = itemIdText
    }
  end

  return transactionItemPayload(itemIdText, {
    name = row.itemName,
    label = row.itemLabel
  })
end

-- Reads one weapon field from either a VORP weapon object or getter method.
local function readVorpWeaponField(weapon, fieldName, getterName)
  if not weapon then
    return nil
  end

  if getterName and type(weapon[getterName]) == "function" then
    local ok, value = pcall(weapon[getterName], weapon)
    if ok and value ~= nil then
      return value
    end
  end

  return weapon[fieldName]
end

-- Converts a VORP weapon object into OmniPanel transfer metadata.
local function weaponPayloadFromVorpWeapon(weaponId, weapon)
  local weaponIdText = tostring(weaponId)
  local weaponName = readVorpWeaponField(weapon, "name", "getName")
  local weaponLabel = readVorpWeaponField(weapon, "label", "getLabel")
  local customLabel = readVorpWeaponField(weapon, "custom_label", "getCustomLabel")
  local serialNumber = readVorpWeaponField(weapon, "serial_number", "getSerialNumber")
  local label = customLabel or weaponLabel

  return {
    itemId = weaponIdText,
    itemName = weaponName and tostring(weaponName) or weaponIdText,
    itemLabel = label and tostring(label) or nil,
    weaponId = weaponIdText,
    weaponName = weaponName and tostring(weaponName) or nil,
    weaponLabel = label and tostring(label) or nil,
    serialNumber = serialNumber and tostring(serialNumber) or nil
  }
end

local function copyWeaponPayload(payload)
  local copied = {}

  for key, value in pairs(payload or {}) do
    copied[key] = value
  end

  return copied
end

local function mergeWeaponPayload(primary, fallback)
  local merged = copyWeaponPayload(fallback)

  for key, value in pairs(primary or {}) do
    if value ~= nil and value ~= "" then
      merged[key] = value
    end
  end

  return merged
end

local function rememberReceivedWeapon(source, payload)
  local target = tonumber(source)

  if not target or type(payload) ~= "table" then
    return
  end

  local weaponId = payload.weaponId
  local weaponName = payload.weaponName
  local serialNumber = payload.serialNumber

  if not weaponId and not weaponName and not serialNumber then
    return
  end

  if not recentReceivedWeapons[target] then
    recentReceivedWeapons[target] = {}
  end

  local received = {
    receivedAt = os.time(),
    itemId = weaponId and tostring(weaponId) or nil,
    itemName = weaponName and tostring(weaponName) or nil,
    itemLabel = payload.weaponLabel and tostring(payload.weaponLabel) or nil,
    weaponId = weaponId and tostring(weaponId) or nil,
    weaponName = weaponName and tostring(weaponName) or nil,
    weaponLabel = payload.weaponLabel and tostring(payload.weaponLabel) or nil,
    serialNumber = serialNumber and tostring(serialNumber) or nil,
    source = "client-receive-weapon"
  }

  table.insert(recentReceivedWeapons[target], 1, received)

  while #recentReceivedWeapons[target] > 8 do
    table.remove(recentReceivedWeapons[target])
  end
end

local function lookupRecentReceivedTargetWeapon(target, fallbackPayload)
  local targetId = tonumber(target)
  local receivedWeapons = targetId and recentReceivedWeapons[targetId] or nil

  if not receivedWeapons then
    return nil
  end

  local now = os.time()
  local fallbackSerial = fallbackPayload and fallbackPayload.serialNumber and tostring(fallbackPayload.serialNumber) or nil
  local candidate = nil

  for _, received in ipairs(receivedWeapons) do
    if now - received.receivedAt <= 8 then
      if fallbackSerial and received.serialNumber == fallbackSerial then
        candidate = received
        break
      end

      if not fallbackSerial and not candidate then
        candidate = received
      end
    end
  end

  if not candidate then
    return nil
  end

  local payload = mergeWeaponPayload(candidate, fallbackPayload)
  payload.oldWeaponId = fallbackPayload and tostring(fallbackPayload.oldWeaponId or fallbackPayload.weaponId or fallbackPayload.itemId) or nil
  payload.newWeaponId = candidate.weaponId or payload.weaponId
  payload.itemId = payload.newWeaponId or payload.itemId
  payload.resolvedBy = fallbackSerial and "client-receive-serial" or "client-receive-latest"

  if payload.weaponId then
    knownWeapons[tostring(payload.weaponId)] = payload
  end

  return payload
end

-- Converts one loadout database row into OmniPanel weapon metadata.
local function weaponPayloadFromLoadoutRow(row, fallbackWeaponId)
  local weaponId = row and row.id or fallbackWeaponId
  local weaponIdText = tostring(weaponId)
  local weaponName = row and row.weaponName and tostring(row.weaponName) or nil
  local label = row and (row.customLabel or row.weaponLabel) or nil

  return {
    itemId = weaponIdText,
    itemName = weaponName or weaponIdText,
    itemLabel = label and tostring(label) or nil,
    weaponId = weaponIdText,
    weaponName = weaponName,
    weaponLabel = label and tostring(label) or nil,
    serialNumber = row and row.serialNumber and tostring(row.serialNumber) or nil
  }
end

-- Gets the VORP inventory API if the resource is available.
local function getVorpInventoryApi()
  if GetResourceState("vorp_inventory") ~= "started" then
    return nil
  end

  local ok, api = pcall(function()
    return exports.vorp_inventory:vorp_inventoryApi()
  end)

  if not ok or not api then
    return nil
  end

  return api
end

-- Caches online player weapons opportunistically during player snapshots.
cacheVorpWeaponsForPlayer = function(source)
  if not logModuleEnabled("transfers") then
    return
  end

  local numericSource = tonumber(source)

  if not numericSource then
    return
  end

  local cacheInterval = Config.WeaponCacheIntervalSeconds or 90
  local now = os.time()

  if not lastWeaponCacheAt[numericSource] then
    -- Spread first-time caches across the interval so a fresh restart does
    -- not read every player's inventory in the same snapshot tick.
    lastWeaponCacheAt[numericSource] = now - math.random(0, math.max(cacheInterval - 1, 0))
    return
  end

  if now - lastWeaponCacheAt[numericSource] < cacheInterval then
    return
  end

  local api = getVorpInventoryApi()

  if not api or type(api.getUserWeapons) ~= "function" then
    return
  end

  lastWeaponCacheAt[numericSource] = now

  local ok, weapons = pcall(api.getUserWeapons, source)

  if not ok or type(weapons) ~= "table" then
    return
  end

  for key, weapon in pairs(weapons) do
    local weaponId = readVorpWeaponField(weapon, "id", "getId") or key

    if weaponId then
      local payload = weaponPayloadFromVorpWeapon(weaponId, weapon)
      knownWeapons[tostring(weaponId)] = payload
    end
  end
end

-- Legacy export lookup for VORP weapons. Database lookup is preferred.
local function lookupVorpWeaponFromExport(source, weaponId)
  local api = getVorpInventoryApi()

  if not api or type(api.getUserWeapon) ~= "function" then
    return nil
  end

  local weaponOk, weapon = pcall(api.getUserWeapon, source, weaponId)

  if not weaponOk or not weapon then
    return nil
  end

  return weaponPayloadFromVorpWeapon(weaponId, weapon)
end

-- Reads weapon name, label and serial directly from VORP loadout by weapon id.
local function lookupVorpWeaponFromLoadout(weaponId)
  local weaponIdText = tostring(weaponId)
  local row = querySingleAwait([[
    SELECT
      id,
      name AS weaponName,
      label AS weaponLabel,
      custom_label AS customLabel,
      serial_number AS serialNumber
    FROM loadout
    WHERE id = ?
    LIMIT 1
  ]], { weaponId })

  if not row then
    return nil
  end

  local payload = weaponPayloadFromLoadoutRow(row, weaponIdText)

  knownWeapons[weaponIdText] = payload

  return payload
end

-- Resolves a weapon id using loadout, export, then local cache fallback.
local function lookupVorpWeapon(source, weaponId)
  local weaponIdText = tostring(weaponId)
  local dbPayload = lookupVorpWeaponFromLoadout(weaponId)

  if dbPayload then
    return dbPayload
  end

  local exportPayload = lookupVorpWeaponFromExport(source, weaponId)

  if exportPayload then
    knownWeapons[weaponIdText] = exportPayload
    return exportPayload
  end

  if knownWeapons[weaponIdText] then
    return knownWeapons[weaponIdText]
  end

  return {
    itemId = weaponIdText,
    itemName = weaponIdText
  }
end

-- After a weapon transfer, VORP creates a new loadout id for the receiver.
-- Serial is the stable identifier, so prefer it over guessing by the newest id.
local function lookupTargetWeaponBySerial(target, serialNumber, fallbackPayload)
  local targetIdentifier = getVorpIdentifier(target)
  local targetCharIdentifier = getVorpCharIdentifier(target)

  if not targetCharIdentifier or not serialNumber or serialNumber == "" then
    return nil
  end

  local row = nil

  if targetIdentifier then
    row = querySingleAwait([[
      SELECT
        id,
        name AS weaponName,
        label AS weaponLabel,
        custom_label AS customLabel,
        serial_number AS serialNumber
      FROM loadout
      WHERE charidentifier = ?
        AND identifier = ?
        AND serial_number = ?
        AND (curr_inv IS NULL OR curr_inv = 'default')
        AND (dropped IS NULL OR dropped = 0)
      ORDER BY id DESC
      LIMIT 1
    ]], { targetCharIdentifier, targetIdentifier, serialNumber })
  else
    row = querySingleAwait([[
      SELECT
        id,
        name AS weaponName,
        label AS weaponLabel,
        custom_label AS customLabel,
        serial_number AS serialNumber
      FROM loadout
      WHERE charidentifier = ?
        AND serial_number = ?
        AND (curr_inv IS NULL OR curr_inv = 'default')
        AND (dropped IS NULL OR dropped = 0)
      ORDER BY id DESC
      LIMIT 1
    ]], { targetCharIdentifier, serialNumber })
  end

  if not row then
    return nil
  end

  local payload = mergeWeaponPayload(weaponPayloadFromLoadoutRow(row, fallbackPayload and fallbackPayload.weaponId or nil), fallbackPayload)
  payload.oldWeaponId = fallbackPayload and tostring(fallbackPayload.oldWeaponId or fallbackPayload.weaponId or fallbackPayload.itemId) or nil
  payload.newWeaponId = payload.weaponId
  payload.itemId = payload.newWeaponId or payload.itemId
  payload.resolvedBy = "serial"

  if payload.weaponId then
    knownWeapons[tostring(payload.weaponId)] = payload
  end

  return payload
end

-- Last-resort fallback for servers where a weapon has no serial.
local function lookupLatestTargetWeapon(target, fallbackPayload)
  local targetIdentifier = getVorpIdentifier(target)
  local targetCharIdentifier = getVorpCharIdentifier(target)

  if not targetCharIdentifier then
    return nil
  end

  local row = nil

  if targetIdentifier then
    row = querySingleAwait([[
      SELECT
        id,
        name AS weaponName,
        label AS weaponLabel,
        custom_label AS customLabel,
        serial_number AS serialNumber
      FROM loadout
      WHERE charidentifier = ?
        AND identifier = ?
        AND (curr_inv IS NULL OR curr_inv = 'default')
        AND (dropped IS NULL OR dropped = 0)
      ORDER BY id DESC
      LIMIT 1
    ]], { targetCharIdentifier, targetIdentifier })
  else
    row = querySingleAwait([[
      SELECT
        id,
        name AS weaponName,
        label AS weaponLabel,
        custom_label AS customLabel,
        serial_number AS serialNumber
      FROM loadout
      WHERE charidentifier = ?
        AND (curr_inv IS NULL OR curr_inv = 'default')
        AND (dropped IS NULL OR dropped = 0)
      ORDER BY id DESC
      LIMIT 1
    ]], { targetCharIdentifier })
  end

  if not row then
    return nil
  end

  local payload = mergeWeaponPayload(weaponPayloadFromLoadoutRow(row, fallbackPayload and fallbackPayload.weaponId or nil), fallbackPayload)
  payload.oldWeaponId = fallbackPayload and tostring(fallbackPayload.oldWeaponId or fallbackPayload.weaponId or fallbackPayload.itemId) or nil
  payload.newWeaponId = payload.weaponId
  payload.itemId = payload.newWeaponId or payload.itemId
  payload.resolvedBy = "fallback-latest-target-loadout"

  if payload.weaponId then
    knownWeapons[tostring(payload.weaponId)] = payload
  end

  return payload
end

-- Queues a weapon transfer after VORP finishes moving the weapon.
local function queueWeaponTransaction(source, target, weaponId)
  if not logModuleEnabled("transfers") then
    return
  end

  local sourceId = tonumber(source)
  local targetId = tonumber(target)

  if not sourceId or not targetId then
    return
  end

  local fallbackPayload = lookupVorpWeapon(sourceId, weaponId)
  fallbackPayload.oldWeaponId = tostring(weaponId)
  fallbackPayload.resolvedBy = fallbackPayload.serialNumber and "source-before-transfer" or "source-before-transfer-no-serial"

  CreateThread(function()
    Wait(900)

    local payload = lookupTargetWeaponBySerial(targetId, fallbackPayload.serialNumber, fallbackPayload)
      or lookupRecentReceivedTargetWeapon(targetId, fallbackPayload)
      or lookupLatestTargetWeapon(targetId, fallbackPayload)
      or fallbackPayload

    if payload then
      payload.lookup = payload.resolvedBy or "post-transfer-target-loadout"
      debugLog(("weapon transfer resolved old=%s new=%s label=%s serial=%s"):format(
        tostring(weaponId),
        tostring(payload.weaponId),
        tostring(payload.itemLabel or payload.itemName),
        tostring(payload.serialNumber)
      ))
    end

    queueTransaction("WEAPON", sourceId, targetId, 1, payload)
  end)
end

local function queueDroppedTransaction(transactionType, source, amount, metadata)
  queueTransaction(transactionType, source, nil, amount, metadata, "DROPPED")
end

local function applyDropMetadata(metadata, observedBy, data)
  local payload = metadata or {}

  payload.action = "DROPPED"
  payload.targetType = "GROUND"
  payload.targetLabel = "Ground"
  payload.observedBy = observedBy

  if type(data) == "table" then
    payload.pickupObject = data.obj and tostring(data.obj) or data.handle and tostring(data.handle) or nil
    payload.pickupUid = data.uid and tostring(data.uid) or nil

    if type(data.position) == "table" then
      payload.x = tonumber(data.position.x)
      payload.y = tonumber(data.position.y)
      payload.z = tonumber(data.position.z)
    end
  end

  return payload
end

local function observeVorpInventoryItemDrop(data)
  if type(data) ~= "table" then
    return
  end

  local sourceId = tonumber(source)
  local amount = tonumber(data.amount) or 0

  if not sourceId or amount <= 0 then
    return
  end

  local itemId = data.id or data.itemId or data.name
  local metadata = lookupVorpInventoryItem(sourceId, itemId) or transactionItemPayload(itemId, nil)
  metadata.itemName = metadata.itemName or (data.name and tostring(data.name) or nil)
  metadata.itemLabel = metadata.itemLabel or metadata.itemName
  metadata.degradation = data.degradation
  metadata.hasMetadata = data.metadata ~= nil

  queueDroppedTransaction("ITEM", sourceId, amount, applyDropMetadata(metadata, "vorpinventory:sharePickupServerItem", data))
end

local function observeVorpInventoryWeaponDrop(data)
  if type(data) ~= "table" then
    return
  end

  local sourceId = tonumber(source)
  local weaponId = data.weaponId or data.id

  if not sourceId or not weaponId then
    return
  end

  local metadata = lookupVorpWeapon(sourceId, weaponId)
  metadata.itemName = metadata.itemName or (data.name and tostring(data.name) or nil)

  queueDroppedTransaction("WEAPON", sourceId, 1, applyDropMetadata(metadata, "vorpinventory:sharePickupServerWeapon", data))
end

local function observeVorpInventoryMoneyDrop(data)
  if type(data) ~= "table" then
    return
  end

  local sourceId = tonumber(source)
  local amount = tonumber(data.amount) or 0

  if not sourceId or amount <= 0 then
    return
  end

  queueDroppedTransaction("MONEY", sourceId, amount, applyDropMetadata({
    itemName = "money",
    itemLabel = "Cash"
  }, "vorpinventory:shareMoneyPickupServer", data))
end

local function observeVorpInventoryGoldDrop(data)
  if type(data) ~= "table" then
    return
  end

  local sourceId = tonumber(source)
  local amount = tonumber(data.amount) or 0

  if not sourceId or amount <= 0 then
    return
  end

  queueDroppedTransaction("GOLD", sourceId, amount, applyDropMetadata({
    itemName = "gold",
    itemLabel = "Gold"
  }, "vorpinventory:shareGoldPickupServer", data))
end

-- Sends queued transfer logs to OmniPanel.
local function flushTransactions()
  if not logModuleEnabled("transfers") then
    pendingTransactions = {}
    return
  end

  if #pendingTransactions == 0 then
    return
  end

  local transactions = pendingTransactions
  pendingTransactions = {}

  request("transactions", {
    transactions = transactions
  })
end

-- Builds player payload for a death log source/killer.
local function getDeathPlayerPayload(source)
  local numericSource = tonumber(source)

  if not numericSource or numericSource <= 0 then
    return nil
  end

  return getPlayerPayload(numericSource)
end

-- Defensive wrapper: if shared/death-causes.lua was not copied, do not crash the server.
local function resolveDeathCause(hash)
  if OmniPanelResolveDeathCause then
    return OmniPanelResolveDeathCause(hash)
  end

  local numericHash = tonumber(hash)

  return {
    hash = numericHash and tostring(numericHash) or nil,
    label = nil,
    category = "UNKNOWN"
  }
end

-- Prevents duplicate death logs when both client and server death events fire.
local function deathRecentlyReported(victimSource)
  local key = tostring(victimSource or "")

  if key == "" then
    return false
  end

  local lastReportedAt = recentDeathReports[key]

  return lastReportedAt ~= nil and os.time() - lastReportedAt < 5
end

-- Marks a victim source as recently logged for death dedupe.
local function markDeathReported(victimSource)
  local key = tostring(victimSource or "")

  if key ~= "" then
    recentDeathReports[key] = os.time()
  end
end

-- Queues a death log received from the client detector or server fallback.
-- This is the main death-log registration function before sending to the panel.
local function queueDeath(payload)
  if not logModuleEnabled("deaths") then
    return
  end

  if type(payload) ~= "table" then
    return
  end

  local victimSource = tonumber(payload.victimSource or source)
  local killerSource = tonumber(payload.killerSource)

  if not victimSource then
    return
  end

  if deathRecentlyReported(victimSource) then
    return
  end

  markDeathReported(victimSource)

  local victimPlayer = getDeathPlayerPayload(victimSource)
  local killerPlayer = getDeathPlayerPayload(killerSource)

  pendingDeaths[#pendingDeaths + 1] = {
    victimSource = victimSource,
    killerSource = killerSource,
    victim = victimPlayer,
    killer = killerPlayer,
    killerType = payload.killerType or "UNKNOWN",
    causeCategory = payload.causeCategory or "UNKNOWN",
    weaponHash = payload.weaponHash,
    weaponName = payload.weaponName,
    causeHash = payload.causeHash,
    x = tonumber(payload.x),
    y = tonumber(payload.y),
    z = tonumber(payload.z),
    metadata = payload.metadata,
    occurredAt = payload.occurredAt or nowIso()
  }

  debugLog(("death queued victim=%s killer=%s source=%s"):format(
    tostring(victimSource),
    tostring(killerSource or "n/a"),
    tostring(payload.metadata and payload.metadata.source or "unknown")
  ))
end

-- Server-side death fallback for VORP death events.
-- It has fewer details than the client detector, but ensures a death is logged.
local function queueServerDeath(victimSource, killerSource, deathCause)
  local numericVictim = tonumber(victimSource)
  local numericKiller = tonumber(killerSource)
  local ped = numericVictim and GetPlayerPed(numericVictim) or nil
  local x, y, z = nil, nil, nil
  local resolvedCause = resolveDeathCause(deathCause)
  local killerType = numericKiller and numericKiller > 0 and "PLAYER" or "UNKNOWN"

  if ped and ped ~= 0 then
    local coords = GetEntityCoords(ped)
    x = coords.x
    y = coords.y
    z = coords.z
  end

  if resolvedCause.category == "ANIMAL" and killerType == "UNKNOWN" then
    killerType = "ANIMAL"
  end

  queueDeath({
    victimSource = numericVictim,
    killerSource = numericKiller and numericKiller > 0 and numericKiller or nil,
    killerType = killerType,
    causeCategory = resolvedCause.category,
    weaponHash = resolvedCause.hash,
    weaponName = resolvedCause.label,
    causeHash = resolvedCause.hash,
    x = x,
    y = y,
    z = z,
    metadata = {
      source = "vorp_core_server",
      deathCause = deathCause,
      resolvedCause = resolvedCause
    }
  })
end

-- Sends queued death logs to OmniPanel.
local function flushDeaths()
  if not logModuleEnabled("deaths") then
    pendingDeaths = {}
    return
  end

  if #pendingDeaths == 0 then
    return
  end

  local deaths = pendingDeaths
  pendingDeaths = {}

  local payload = {
    deaths = deaths
  }

  local function onDeathsResponse(statusCode, responseBody)
    if statusCode >= 200 and statusCode < 300 and responseBody and responseBody ~= "" then
      local ok, decoded = pcall(json.decode, responseBody)

      if ok and decoded and decoded.failedDeaths and decoded.failedDeaths > 0 then
        log(("deaths synced with %s failed deaths"):format(decoded.failedDeaths))

        for _, failure in ipairs(decoded.failures or {}) do
          log(("death failure source=%s error=%s"):format(failure.victimSource or "n/a", failure.error or "n/a"))
        end
      end
    end
  end

  request("deaths", payload, onDeathsResponse)
end

-- Native disconnect event. Used for real leave logs.
AddEventHandler("playerDropped", function(reason)
  local source = source
  local numericSource = tonumber(source)
  local matchedKey = nil
  local matchedPlayer = nil

  if numericSource then
    lastWeaponCacheAt[numericSource] = nil
    recentReceivedWeapons[numericSource] = nil
  end

  for key, player in pairs(knownPlayers) do
    if player.source == numericSource then
      matchedKey = key
      matchedPlayer = player
      break
    end
  end

  if matchedPlayer then
    queuePlayerEvent("DROPPED", matchedPlayer, reason)
    knownPlayers[matchedKey] = nil
  end
end)

-- VORP inventory transfer hooks. They observe existing events without editing VORP.
RegisterNetEvent("vorpinventory:giveMoneyToPlayer")
AddEventHandler("vorpinventory:giveMoneyToPlayer", function(target, amount)
  queueTransaction("MONEY", source, target, amount)
end)

RegisterNetEvent("vorpinventory:giveGoldToPlayer")
AddEventHandler("vorpinventory:giveGoldToPlayer", function(target, amount)
  queueTransaction("GOLD", source, target, amount)
end)

RegisterNetEvent("vorpinventory:serverGiveItem")
AddEventHandler("vorpinventory:serverGiveItem", function(itemId, amount, target)
  queueTransaction("ITEM", source, target, amount, lookupVorpInventoryItem(source, itemId))
end)

RegisterNetEvent("vorpinventory:serverGiveWeapon")
AddEventHandler("vorpinventory:serverGiveWeapon", function(weaponId, target)
  queueWeaponTransaction(source, target, weaponId)
end)

-- VORP inventory drop hooks. These observe confirmed classic VORP pickup creation events server-side.
RegisterNetEvent("vorpinventory:sharePickupServerItem")
AddEventHandler("vorpinventory:sharePickupServerItem", function(data)
  observeVorpInventoryItemDrop(data)
end)

RegisterNetEvent("vorpinventory:sharePickupServerWeapon")
AddEventHandler("vorpinventory:sharePickupServerWeapon", function(data)
  observeVorpInventoryWeaponDrop(data)
end)

RegisterNetEvent("vorpinventory:shareMoneyPickupServer")
AddEventHandler("vorpinventory:shareMoneyPickupServer", function(data)
  observeVorpInventoryMoneyDrop(data)
end)

RegisterNetEvent("vorpinventory:shareGoldPickupServer")
AddEventHandler("vorpinventory:shareGoldPickupServer", function(data)
  observeVorpInventoryGoldDrop(data)
end)

-- Client death detector sends detailed death payloads here.
RegisterNetEvent("omnipanel:deathObserved")
AddEventHandler("omnipanel:deathObserved", function(payload)
  queueDeath(payload)
end)

-- Client-side VORP receive event observer. Used only to enrich a real server-side transfer.
RegisterNetEvent("omnipanel:weaponReceived")
AddEventHandler("omnipanel:weaponReceived", function(payload)
  rememberReceivedWeapon(source, payload)
end)

-- VORP death event fallback. Useful when the client detector misses a death.
RegisterNetEvent("vorp_core:Server:OnPlayerDeath")
AddEventHandler("vorp_core:Server:OnPlayerDeath", function(killerServerId, deathCause)
  queueServerDeath(source, killerServerId, deathCause)
end)

-- Older/simple VORP dead-state fallback. It logs death without killer/cause details.
RegisterNetEvent("vorp:ImDead")
AddEventHandler("vorp:ImDead", function(isDead)
  local victimSource = source

  if not isDead or deathRecentlyReported(victimSource) then
    return
  end

  CreateThread(function()
    Wait(1200)

    if not deathRecentlyReported(victimSource) then
      queueServerDeath(victimSource, nil, nil)
    end
  end)
end)

-- Heartbeat loop. Keeps the server marked online and receives module switches.
CreateThread(function()
  local version = GetResourceMetadata(resourceName, "version", 0) or "1.0.0"
  log(("OmniPanel agent v%s — SiloTek · read-only telemetry"):format(version))
  log(("framework=%s · heartbeat=%ss · snapshot=%ss · logs=%ss"):format(
    Config.Framework or "vorp",
    Config.HeartbeatIntervalSeconds or 45,
    Config.PlayerSnapshotIntervalSeconds or 30,
    Config.LogFlushIntervalSeconds or 10
  ))

  while true do
    sendHeartbeat()
    Wait((Config.HeartbeatIntervalSeconds or 30) * 1000)
  end
end)

-- Online player snapshot loop.
CreateThread(function()
  Wait(1500)

  while true do
    sendPlayerSnapshot()
    Wait((Config.PlayerSnapshotIntervalSeconds or 15) * 1000)
  end
end)

-- Flush loop. Sends all queued logs in batches.
CreateThread(function()
  Wait(5000)

  while true do
    flushPlayerEvents()
    flushTransactions()
    flushDeaths()
    Wait((Config.LogFlushIntervalSeconds or 10) * 1000)
  end
end)
