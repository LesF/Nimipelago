## Nimipelago — thin game entry point wiring headless simulation to raylib.
##
## Controls:
##   M / T / B / C : Map Orbit / Tail Cam / Bumper Cam / Free Camera
##   V / Click     : (Map view) Select any driveable vehicle on the island
##   F             : (Driving views) Switch to nearest nearby driveable vehicle
##   W/S A/D       : Orbit (Map) or Drive (Tail / Bumper)
##   O / Tab       : Toggle Inventory & Factory Overview panel
##   1 / 2         : Switch active island
##   E             : Export LibreOffice-ready CSVs to exports/latest/
##   F5 / F6       : Quick-load / Quick-save saves/slot1.json
##   [ / ]         : Adjust terrain seed (devTools / unlocked islands only)

import std/[algorithm, math, options, os, strformat, tables]
import raylib
import world/[terrain, terrain_render, island_data, vehicle_render, building_render]
import sim/[catalog, state]
import data/[persistence, export_report]
import ui/overview

const
  CatalogFile = "data/catalog.json"
  IslandsDir = "data/islands"
  SaveFile = "saves/slot1.json"
  ExportDir = "exports/latest"
  SwitchRadius = 32.0f

proc nodeColor(res: ResourceId): Color =
  case string(res)
  of "timber": Color(r: 46, g: 160, b: 67, a: 255)
  of "iron_ore": Color(r: 210, g: 115, b: 55, a: 255)
  else: Color(r: 220, g: 200, b: 60, a: 255)

proc orderedIslandDefs(defs: Table[IslandId, IslandDef]): seq[IslandDef] =
  for _, d in defs:
    result.add d
  result.sort do (a, b: IslandDef) -> int:
    result = cmp(a.tier, b.tier)
    if result == 0: result = cmp(string(a.id), string(b.id))

proc spawnStarterFleet(isl: var IslandState, cat: Catalog, def: IslandDef,
    terra: Terrain) =
  ## Seeds a starter set of all 6 vehicle models if the island has none yet.
  if isl.vehicles.len > 0 or cat.data.vehicles.len == 0: return
  var cx = 0.0f
  var cz = 0.0f
  if def.resourceNodes.len > 0:
    cx = def.resourceNodes[0].x
    cz = def.resourceNodes[0].z
  # Place driveable vehicles near the first resource node (close enough to test switching),
  # and a second truck slightly farther away to test map-view selection.
  let placements = [
    ("truck", cx + 14.0f, cz + 0.0f, 0.0f),
    ("truck_flat", cx + 28.0f, cz + 6.0f, 25.0f),
    ("delivery", cx + 14.0f, cz - 18.0f, 90.0f),
    ("delivery_flat", cx + 95.0f, cz + 45.0f, 180.0f),
    ("tractor", cx - 14.0f, cz + 8.0f, 40.0f),
    ("tractor_shovel", cx - 18.0f, cz - 12.0f, -30.0f),
  ]
  for (idStr, x, z, yaw) in placements:
    let tid = VehicleTypeId(idStr)
    if cat.hasVehicle(tid):
      let clampX = clamp(x, -terra.def.worldSize * 0.45f, terra.def.worldSize * 0.45f)
      let clampZ = clamp(z, -terra.def.worldSize * 0.45f, terra.def.worldSize * 0.45f)
      discard isl.spawnVehicle(cat, tid, clampX, clampZ, yaw)

proc main() =
  let cat = loadCatalog(CatalogFile)
  var islandDefs = loadIslandDefs(IslandsDir)
  let orderedDefs = orderedIslandDefs(islandDefs)
  doAssert orderedDefs.len > 0, "No island manifests found in " & IslandsDir

  # Ensure each island has deterministic resource nodes for its resolved terrain.
  var activeDef = orderedDefs[0]
  var mapDef = activeDef.resolveMapDef(".")
  var terra = generate(mapDef)
  if activeDef.resourceNodes.len == 0 and activeDef.proceduralRules.len > 0:
    activeDef.resourceNodes = activeDef.findProceduralNodes(terra)
    islandDefs[activeDef.id] = activeDef

  var world = initWorld(orderedDefs)
  # Seed a tiny starter stockpile on island 1 so overview isn't empty on boot.
  world.islands[orderedDefs[0].id].inventory.addStock(ResourceId("timber"),
      20.0f, trackProduced = false)
  world.islands[orderedDefs[0].id].inventory.addStock(ResourceId("iron_ore"),
      10.0f, trackProduced = false)
  # Seed one starter miner (building-n.glb) and one factory (building-m.glb) so both models are visible.
  if activeDef.resourceNodes.len > 0:
    let n0 = activeDef.resourceNodes[0]
    let minerRecipe = if string(n0.resource) == "iron_ore": RecipeId(
        "mine_iron") else: RecipeId("log_timber")
    discard world.islands[orderedDefs[0].id].placeFactory(
      cat, activeDef, BuildingId("extractor"), minerRecipe, n0.x, n0.z, some(n0.id))
    let facRecipe = if string(n0.resource) == "iron_ore": RecipeId(
        "smelt_iron") else: RecipeId("saw_planks")
    discard world.islands[orderedDefs[0].id].placeFactory(
      cat, activeDef, BuildingId("workshop"), facRecipe, n0.x + 28.0f, n0.z - 22.0f)
  world.islands[orderedDefs[0].id].spawnStarterFleet(cat, activeDef, terra)

  setConfigFlags(flags(WindowResizable, VsyncHint))
  initWindow(1600, 900, "Nimipelago")
  defer: closeWindow()
  setTargetFPS(60)

  var renderer = initTerrainRenderer(terra)
  var vehicleRenderer = initVehicleRenderer(cat)
  var buildingRenderer = initBuildingRenderer(cat)
  let skyColor = Color(r: 158, g: 199, b: 235, a: 255)
  let sunPos = Vector3(x: 120.0, y: 240.0, z: 70.0)

  var camera = Camera3D(
    position: Vector3(x: 0, y: 380, z: 680),
    target: Vector3(x: 0, y: 0, z: 0),
    up: Vector3(x: 0, y: 1, z: 0),
    fovy: 45.0,
    projection: Perspective
  )

  type CamMode = enum cmMap, cmTail, cmBumper, cmFree
  var camMode = cmMap
  var snapTailCam = true
  var mapYaw: float32 = 25.0
  var mapPitch: float32 = 42.0
  var mapDist: float32 = mapDef.worldSize * 1.15f
  var showOverview = true
  var toastMsg = ""
  var toastTimer = 0.0f

  proc notify(msg: string) =
    toastMsg = msg
    toastTimer = 2.5f

  proc switchIsland(idx: int, r: var TerrainRenderer) =
    if idx < 0 or idx >= orderedDefs.len: return
    let nextId = orderedDefs[idx].id
    if nextId == world.activeIslandId: return
    world.activeIslandId = nextId
    activeDef = islandDefs[nextId]
    mapDef = activeDef.resolveMapDef(".")
    terra = generate(mapDef)
    if activeDef.resourceNodes.len == 0 and activeDef.proceduralRules.len > 0:
      activeDef.resourceNodes = activeDef.findProceduralNodes(terra)
      islandDefs[nextId] = activeDef
    world.islands[nextId].spawnStarterFleet(cat, activeDef, terra)
    r.updateTerrain(terra)
    mapDist = mapDef.worldSize * 1.15f
    notify(&"Loaded island: {activeDef.name} (seed {mapDef.seed})")

  while not windowShouldClose():
    let dt = getFrameTime()
    if toastTimer > 0.0f:
      toastTimer -= dt

    # Advance headless simulation continuously.
    world.tick(cat, islandDefs, dt)
    let activeIsl = addr world.islands[world.activeIslandId]
    var activeVehIdx = activeIsl[].activeVehicleIndex

    # Toggle overview panel
    if isKeyPressed(O) or isKeyPressed(Tab):
      showOverview = not showOverview

    # Camera mode toggle
    if isKeyPressed(M):
      camMode = cmMap
      enableCursor()
    if isKeyPressed(T) and activeVehIdx >= 0:
      camMode = cmTail
      snapTailCam = true
      enableCursor()
    if isKeyPressed(B) and activeVehIdx >= 0:
      camMode = cmBumper
      enableCursor()
    if isKeyPressed(C):
      camMode = if camMode == cmFree: cmMap else: cmFree
      if camMode == cmFree: disableCursor() else: enableCursor()

    # Vehicle selection
    let nearbyIdx = if camMode in {cmTail, cmBumper}:
                      activeIsl[].nearestOtherDriveable(SwitchRadius)
                    else: -1

    if camMode == cmMap:
      # In Map view, select ANY driveable vehicle regardless of proximity.
      if isKeyPressed(V):
        let nextOpt = activeIsl[].cycleDriveableVehicle()
        if nextOpt.isSome:
          activeVehIdx = activeIsl[].activeVehicleIndex
          let vName = cat.getVehicle(activeIsl[].vehicles[
              activeVehIdx].typeId).name
          notify(&"Selected {vName} ({activeIsl[].vehicles[activeVehIdx].id})")
      if isMouseButtonPressed(MouseButton.Left) and not (showOverview and
          getMouseX() < 470 and getMouseY() < 504):
        let mx = getMouseX().float32
        let my = getMouseY().float32
        var bestIdx = -1
        var bestPx = 28.0f
        for i, v in activeIsl[].vehicles:
          if not v.driveable: continue
          let hy = terra.heightAt(v.x, v.z)
          let sp = getWorldToScreen(Vector3(x: v.x, y: hy + 2.0f, z: v.z), camera)
          let dx = sp.x - mx
          let dy = sp.y - my
          let d = sqrt(dx * dx + dy * dy)
          if d < bestPx:
            bestPx = d
            bestIdx = i
        if bestIdx >= 0:
          discard activeIsl[].selectVehicle(activeIsl[].vehicles[bestIdx].id)
          activeVehIdx = bestIdx
          let vName = cat.getVehicle(activeIsl[].vehicles[bestIdx].typeId).name
          notify(&"Selected {vName} ({activeIsl[].vehicles[bestIdx].id})")
    elif camMode in {cmTail, cmBumper}:
      # In driving views, switch only to a nearby driveable vehicle.
      if isKeyPressed(F):
        if nearbyIdx >= 0:
          discard activeIsl[].selectVehicle(activeIsl[].vehicles[nearbyIdx].id)
          activeVehIdx = nearbyIdx
          let vName = cat.getVehicle(activeIsl[].vehicles[
              activeVehIdx].typeId).name
          notify(&"Switched to {vName}")
        else:
          notify("No other driveable vehicle nearby (use M + V or click in Map view)")

    # Quick island switching (1..9)
    if isKeyPressed(One): switchIsland(0, renderer)
    if isKeyPressed(Two): switchIsland(1, renderer)

    # Save / Load / LibreOffice CSV Export
    if isKeyPressed(F6):
      saveWorld(world, SaveFile)
      notify("Saved to " & SaveFile)
    if isKeyPressed(F5):
      if fileExists(SaveFile):
        world = loadWorld(SaveFile)
        activeDef = islandDefs[world.activeIslandId]
        mapDef = activeDef.resolveMapDef(".")
        terra = generate(mapDef)
        renderer.updateTerrain(terra)
        notify("Loaded " & SaveFile)
      else:
        notify("No save file at " & SaveFile)
    if isKeyPressed(E):
      exportWorldCsv(world, cat, islandDefs, ExportDir)
      notify("Exported CSVs to " & ExportDir)

    # Seed editing (gated by compile-time devTools/allowMods or unlocked seed)
    if activeDef.canSetSeed():
      var regen = false
      if isKeyPressed(LeftBracket):
        mapDef.seed -= 1
        regen = true
      if isKeyPressed(RightBracket):
        mapDef.seed += 1
        regen = true
      if regen:
        terra = generate(mapDef)
        renderer.updateTerrain(terra)
        let warnings = activeDef.validateNodes(terra)
        notify(&"Seed {mapDef.seed} ({warnings.len} node warnings)")

    # Driving update when in Tail / Bumper view
    if camMode in {cmTail, cmBumper} and activeVehIdx >= 0:
      let veh = addr activeIsl[].vehicles[activeVehIdx]
      let vDef = cat.getVehicle(veh.typeId)
      var throttle = 0.0f
      if isKeyDown(W) or isKeyDown(Up): throttle += 1.0f
      if isKeyDown(S) or isKeyDown(Down): throttle -= 0.65f
      var steer = 0.0f
      if isKeyDown(A) or isKeyDown(Left): steer += 1.0f
      if isKeyDown(D) or isKeyDown(Right): steer -= 1.0f

      let targetSpeed = throttle * vDef.maxSpeed
      veh.speed += (targetSpeed - veh.speed) * min(1.0f, 6.0f * dt)
      if abs(veh.speed) > 0.5f:
        let dirSign = if veh.speed >= 0.0f: 1.0f else: -1.0f
        veh.yawDeg += steer * vDef.turnRateDeg * dirSign * dt

      let yawRad = veh.yawDeg * (PI / 180.0f)
      let halfBound = mapDef.worldSize * 0.48f
      let nextX = clamp(veh.x + sin(yawRad) * veh.speed * dt, -halfBound, halfBound)
      let nextZ = clamp(veh.z + cos(yawRad) * veh.speed * dt, -halfBound, halfBound)
      if terra.canEnter(nextX, nextZ, TruckMobility):
        veh.x = nextX
        veh.z = nextZ
      else:
        veh.speed *= 0.2f

    # Camera update
    case camMode
    of cmMap:
      if isKeyDown(A) or isKeyDown(Left): mapYaw -= 55.0f * dt
      if isKeyDown(D) or isKeyDown(Right): mapYaw += 55.0f * dt
      if isKeyDown(W) or isKeyDown(Up): mapPitch = clamp(mapPitch + 40.0f * dt,
          20.0f, 88.0f)
      if isKeyDown(S) or isKeyDown(Down): mapPitch = clamp(mapPitch - 40.0f *
          dt, 20.0f, 88.0f)
      let wheel = getMouseWheelMove()
      if wheel != 0.0f:
        mapDist = clamp(mapDist - wheel * mapDef.worldSize * 0.08f,
                        mapDef.worldSize * 0.15f, mapDef.worldSize * 2.2f)
      let yr = mapYaw * (PI / 180.0f)
      let pr = mapPitch * (PI / 180.0f)
      let horiz = cos(pr) * mapDist
      camera.position = Vector3(
        x: sin(yr) * horiz,
        y: mapDef.seaLevel + sin(pr) * mapDist,
        z: cos(yr) * horiz
      )
      camera.target = Vector3(x: 0.0f, y: mapDef.seaLevel, z: 0.0f)
      camera.up = Vector3(x: 0.0f, y: 1.0f, z: 0.0f)
    of cmTail:
      if activeVehIdx >= 0:
        let veh = activeIsl[].vehicles[activeVehIdx]
        let vDef = cat.getVehicle(veh.typeId)
        let pose = vehicleRenderer.getVehiclePose(terra, veh, vDef.scale)
        let backDist = 18.0f * (vDef.scale / 3.0f)
        let height = 10.0f * (vDef.scale / 3.0f)
        let desiredX = pose.pos.x - pose.flatFwd.x * backDist
        let desiredZ = pose.pos.z - pose.flatFwd.z * backDist
        # Keep the camera above the ground at the camera and along the sightline.
        var desiredY = max(pose.pos.y + height, terra.heightAt(desiredX,
            desiredZ) + 4.5f)
        for frac in [0.25f, 0.5f, 0.75f]:
          let sx = desiredX + (pose.pos.x - desiredX) * frac
          let sz = desiredZ + (pose.pos.z - desiredZ) * frac
          let g = terra.heightAt(sx, sz)
          desiredY = max(desiredY, g + 5.5f + frac * 1.5f)
        if snapTailCam:
          camera.position = Vector3(x: desiredX, y: desiredY, z: desiredZ)
          snapTailCam = false
        else:
          let lerpT = min(1.0f, 10.0f * dt)
          camera.position = Vector3(
            x: camera.position.x + (desiredX - camera.position.x) * lerpT,
            y: camera.position.y + (desiredY - camera.position.y) * lerpT,
            z: camera.position.z + (desiredZ - camera.position.z) * lerpT
          )
        camera.target = Vector3(
          x: pose.pos.x + pose.flatFwd.x * 6.0f,
          y: pose.pos.y + 2.5f,
          z: pose.pos.z + pose.flatFwd.z * 6.0f
        )
        camera.up = Vector3(x: 0.0f, y: 1.0f, z: 0.0f)
    of cmBumper:
      if activeVehIdx >= 0:
        let veh = activeIsl[].vehicles[activeVehIdx]
        let vDef = cat.getVehicle(veh.typeId)
        let pose = vehicleRenderer.getVehiclePose(terra, veh, vDef.scale)
        let fwdOff = vDef.bumperOffset * vDef.scale
        let upOff = vDef.bumperHeight * vDef.scale
        camera.position = Vector3(
          x: pose.pos.x + pose.fwd.x * fwdOff + pose.up.x * upOff,
          y: pose.pos.y + pose.fwd.y * fwdOff + pose.up.y * upOff,
          z: pose.pos.z + pose.fwd.z * fwdOff + pose.up.z * upOff
        )
        camera.target = Vector3(
          x: camera.position.x + pose.fwd.x * 20.0f,
          y: camera.position.y + pose.fwd.y * 20.0f,
          z: camera.position.z + pose.fwd.z * 20.0f
        )
        camera.up = pose.up
    of cmFree:
      updateCamera(camera, Free)

    renderer.setFogDensity(if camMode == cmMap: 0.0f else: 0.0012f)
    renderer.setViewPos(camera.position)

    beginDrawing()
    clearBackground(skyColor)

    beginMode3D(camera)
    renderer.drawTerrain()
    drawSphere(sunPos, 8.0f, Yellow)

    # Draw resource node beacons (hide once an extractor is placed on the node)
    for node in activeDef.resourceNodes:
      var hasExtractor = false
      for f in activeIsl[].factories:
        if f.nodeId.isSome and f.nodeId.get == node.id and
           cat.hasBuilding(f.buildingId) and cat.getBuilding(
               f.buildingId).kind == bkExtractor:
          hasExtractor = true
          break
      if hasExtractor: continue
      let hy = terra.heightAt(node.x, node.z)
      let col = nodeColor(node.resource)
      drawCylinder(Vector3(x: node.x, y: hy, z: node.z), 4.0f, 4.0f, 18.0f, 8, col)
      drawSphere(Vector3(x: node.x, y: hy + 22.0f, z: node.z), 6.0f, col)

    # Draw miners & factories
    for f in activeIsl[].factories:
      buildingRenderer.drawFactory(cat, terra, f)

    # Draw vehicles
    for i, v in activeIsl[].vehicles:
      vehicleRenderer.drawVehicle(cat, terra, v,
                                  isActive = (i == activeVehIdx),
                                  isNearbyTarget = (i == nearbyIdx),
                                  dt = dt)

    # Draw translucent sea after opaque geometry for proper depth/alpha blending
    renderer.drawSea()
    endMode3D()

    drawFPS(10, 10)
    let modeName = case camMode
      of cmMap: "Map"
      of cmTail: "Tail Cam"
      of cmBumper: "Bumper Cam"
      of cmFree: "Free Cam"
    drawText(&"Island: {activeDef.name} | Cam: {modeName} (M/T/B/C) | O/Tab Overview | 1/2 Island | E CSV | F5/F6 Save",
             10, 34, 16, Darkblue)

    if activeVehIdx >= 0:
      let av = activeIsl[].vehicles[activeVehIdx]
      let vName = cat.getVehicle(av.typeId).name
      if camMode == cmMap:
        drawText(&"Active vehicle: {vName} ({av.id}) | V or Left-Click any green-ringed vehicle",
                 10, 56, 15, Darkgreen)
      elif camMode in {cmTail, cmBumper}:
        if nearbyIdx >= 0:
          let nvName = cat.getVehicle(activeIsl[].vehicles[
              nearbyIdx].typeId).name
          drawText(&"Driving: {vName} | Press F to switch to nearby {nvName}",
                   10, 56, 15, Darkgreen)
        else:
          drawText(&"Driving: {vName} | W/S Drive, A/D Steer (no other driveable vehicle in range)",
                   10, 56, 15, Darkgray)

    if activeDef.canSetSeed():
      drawText("Dev/Mod: [ / ] adjust seed", 10, 76, 15, Maroon)

    if showOverview:
      drawOverviewPanel(world, cat, islandDefs, 10, 100, 460, 420)

    if toastTimer > 0.0f:
      drawText(toastMsg, 10, getScreenHeight() - 32, 18, Darkgreen)

    endDrawing()

  buildingRenderer.unloadBuildings()
  vehicleRenderer.unloadVehicles()
  renderer.unloadTerrain()

main()
