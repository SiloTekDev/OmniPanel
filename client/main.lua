local lastDeathReportAt = 0
local wasDead = false
local lastDamage = nil

-- Defensive wrapper: if shared/death-causes.lua was not copied, do not crash the client.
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

-- Converts a RedM vector into plain JSON fields.
local function vectorPayload(coords)
  if not coords then
    return nil, nil, nil
  end

  return coords.x, coords.y, coords.z
end

-- Detects whether the killer was another player, NPC/ped, vehicle, self, or environment.
local function getKillerType(killerEntity, victimPed, killerServerId)
  if killerServerId and killerServerId > 0 then
    return "PLAYER"
  end

  if not killerEntity or killerEntity == 0 then
    return "ENVIRONMENT"
  end

  if killerEntity == victimPed then
    return "SELF"
  end

  local entityType = GetEntityType(killerEntity)

  if entityType == 1 then
    return "PED"
  end

  if entityType == 2 then
    return "VEHICLE"
  end

  return "UNKNOWN"
end

-- Reads the RedM native death cause used by body-check scripts.
local function getNativeDeathCause(victimPed)
  local ok, causeHash = pcall(function()
    return Citizen.InvokeNative(0x16FFE42AB2D2DC59, victimPed)
  end)

  if ok and causeHash and causeHash ~= 0 then
    return tonumber(causeHash)
  end

  return nil
end

-- Falls back through all available sources until a valid death cause hash is found.
local function getBestDeathCause(victimPed, frameworkCauseHash)
  local frameworkHash = tonumber(frameworkCauseHash)

  if frameworkHash and frameworkHash ~= 0 then
    return frameworkHash, "framework"
  end

  local nativeHash = getNativeDeathCause(victimPed)

  if nativeHash then
    return nativeHash, "native_cause"
  end

  local pedCauseHash = GetPedCauseOfDeath(victimPed)

  if pedCauseHash and pedCauseHash ~= 0 then
    return tonumber(pedCauseHash), "ped_cause"
  end

  local damageHash = lastDamage and tonumber(lastDamage.weaponHash)

  if damageHash and damageHash ~= 0 then
    return damageHash, "last_damage"
  end

  return nil, "unknown"
end

-- Converts raw death data into the broad category saved by OmniPanel.
local function categorizeDeath(killerType, resolvedCause)
  if killerType == "SELF" then
    return "SELF"
  end

  if resolvedCause and resolvedCause.category and resolvedCause.category ~= "UNKNOWN" then
    return resolvedCause.category
  end

  if killerType == "VEHICLE" then
    return "VEHICLE"
  end

  if killerType == "ANIMAL" then
    return "ANIMAL"
  end

  return "UNKNOWN"
end

-- If the killer entity is a player ped, resolve it to the server source ID.
local function getKillerServerId(killerEntity)
  if not killerEntity or killerEntity == 0 then
    return nil
  end

  if not IsPedAPlayer(killerEntity) then
    return nil
  end

  local killerPlayer = NetworkGetPlayerIndexFromPed(killerEntity)

  if not killerPlayer then
    return nil
  end

  local serverId = GetPlayerServerId(killerPlayer)

  if serverId and serverId > 0 then
    return serverId
  end

  return nil
end

-- Main death reporter. Sends one structured death event to the server-side agent queue.
local function reportDeath(sourceName, frameworkKillerServerId, frameworkCauseHash)
  if Config.EnableDeathLogs == false then
    return
  end

  local now = GetGameTimer()

  if now - lastDeathReportAt < 5000 then
    return
  end

  local victimPed = PlayerPedId()

  if not victimPed or victimPed == 0 then
    return
  end

  local killerEntity = GetPedSourceOfDeath(victimPed)
  local killerServerId = tonumber(frameworkKillerServerId) or getKillerServerId(killerEntity)
  local causeHash, causeSource = getBestDeathCause(victimPed, frameworkCauseHash)
  local resolvedCause = resolveDeathCause(causeHash)
  local killerType = getKillerType(killerEntity, victimPed, killerServerId)
  local coords = GetEntityCoords(victimPed)
  local x, y, z = vectorPayload(coords)

  if resolvedCause.category == "ANIMAL" and killerType == "PED" then
    killerType = "ANIMAL"
  end

  lastDeathReportAt = now

  TriggerServerEvent("omnipanel:deathObserved", {
    victimSource = GetPlayerServerId(PlayerId()),
    killerSource = killerServerId,
    killerType = killerType,
    causeCategory = categorizeDeath(killerType, resolvedCause),
    weaponHash = resolvedCause.hash,
    weaponName = resolvedCause.label,
    causeHash = resolvedCause.hash,
    x = x,
    y = y,
    z = z,
    metadata = {
      source = sourceName,
      clientGameTimer = now,
      causeSource = causeSource,
      killerEntity = killerEntity,
      killerEntityType = killerEntity and killerEntity ~= 0 and GetEntityType(killerEntity) or nil,
      killerModel = killerEntity and killerEntity ~= 0 and tostring(GetEntityModel(killerEntity)) or nil,
      resolvedCause = resolvedCause,
      lastDamage = lastDamage,
    }
  })
end

-- Keeps the latest damage event in memory so death logs can include extra context.
AddEventHandler("gameEventTriggered", function(eventName, args)
  if eventName ~= "CEventNetworkEntityDamage" then
    return
  end

  local victimPed = PlayerPedId()

  if not victimPed or victimPed == 0 or not args or args[1] ~= victimPed then
    return
  end

  lastDamage = {
    event = eventName,
    attacker = args[2],
    weaponHash = args[7] or args[5] or args[4],
    capturedAtGameTimer = GetGameTimer(),
  }
end)

-- Preferred VORP client death hook. Gives us framework-provided killer/cause data when available.
RegisterNetEvent("vorp_core:Client:OnPlayerDeath")
AddEventHandler("vorp_core:Client:OnPlayerDeath", function(killerServerId, deathCause)
  reportDeath("vorp_core", killerServerId, deathCause)
end)

-- VORP sends this to the receiver after a weapon is registered with its new id.
-- The server-side agent pairs it with the real transfer event before saving a log.
RegisterNetEvent("vorpInventory:receiveWeapon")
AddEventHandler("vorpInventory:receiveWeapon", function(weaponId, _identifier, weaponName, _ammo, label, serialNumber, customLabel, _source, customDesc, weight)
  TriggerServerEvent("omnipanel:weaponReceived", {
    weaponId = weaponId,
    weaponName = weaponName,
    weaponLabel = customLabel or label,
    serialNumber = serialNumber,
    customDesc = customDesc,
    weight = weight,
    clientGameTimer = GetGameTimer()
  })
end)

-- Generic fallback. Detects the local player becoming dead even if the framework hook did not fire.
CreateThread(function()
  while true do
    if Config.EnableDeathLogs == false then
      Wait(2000)
    else
      local ped = PlayerPedId()
      local isDead = ped and ped ~= 0 and IsEntityDead(ped)

      if isDead and not wasDead then
        reportDeath("entity_dead")
      end

      if not isDead then
        wasDead = false
      else
        wasDead = true
      end

      Wait(750)
    end
  end
end)
