## Nimipelago — thin game entry point wiring headless simulation to raylib.
##
## Controls:
##   M / C        : Map Orbit / Free Camera
##   O / Tab      : Toggle Inventory & Factory Overview panel
##   1 / 2        : Switch active island
##   E            : Export LibreOffice-ready CSVs to exports/latest/
##   F5 / F6      : Quick-load / Quick-save saves/slot1.json
##   [ / ]        : Adjust terrain seed (devTools / unlocked islands only)

import std/[algorithm, math, os, strformat, tables]
import raylib
import world/[terrain, terrain_render, island_data]
import sim/[catalog, state]
import data/[persistence, export_report]
import ui/overview

const
  CatalogFile = "data/catalog.json"
  IslandsDir = "data/islands"
  SaveFile = "saves/slot1.json"
  ExportDir = "exports/latest"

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

  initWindow(1280, 800, "Nimipelago")
  setTargetFPS(60)

  var renderer = initTerrainRenderer(terra)
  let skyColor = Color(r: 158, g: 199, b: 235, a: 255)
  let sunPos = Vector3(x: 120.0, y: 240.0, z: 70.0)

  var camera = Camera3D(
    position: Vector3(x: 0, y: 380, z: 680),
    target: Vector3(x: 0, y: 0, z: 0),
    up: Vector3(x: 0, y: 1, z: 0),
    fovy: 45.0,
    projection: Perspective
  )

  type CamMode = enum cmMap, cmFree
  var camMode = cmMap
  var mapYaw: float32 = 25.0
  var mapPitch: float32 = 42.0
  var mapDist: float32 = mapDef.worldSize * 1.15f
  var showOverview = true
  var toastMsg = ""
  var toastTimer = 0.0f

  proc notify(msg: string) =
    toastMsg = msg
    toastTimer = 2.5f

  proc switchIsland(idx: int) =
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
    renderer.updateTerrain(terra)
    mapDist = mapDef.worldSize * 1.15f
    notify(&"Loaded island: {activeDef.name} (seed {mapDef.seed})")

  while not windowShouldClose():
    let dt = getFrameTime()
    if toastTimer > 0.0f:
      toastTimer -= dt

    # Advance headless simulation continuously.
    world.tick(cat, islandDefs, dt)

    # Toggle overview panel
    if isKeyPressed(O) or isKeyPressed(Tab):
      showOverview = not showOverview

    # Camera mode toggle
    if isKeyPressed(M):
      camMode = cmMap
      enableCursor()
    if isKeyPressed(C):
      camMode = if camMode == cmFree: cmMap else: cmFree
      if camMode == cmFree: disableCursor() else: enableCursor()

    # Quick island switching (1..9)
    if isKeyPressed(One): switchIsland(0)
    if isKeyPressed(Two): switchIsland(1)

    # Save / Load / LibreOffice CSV Export
    if isKeyPressed(F6):
      saveWorld(world, SaveFile)
      notify("Saved to " & SaveFile)
    if isKeyPressed(F5):
      if fileExists(SaveFile):
        world = loadWorld(SaveFile)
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
                        mapDef.worldSize * 0.25f, mapDef.worldSize * 2.2f)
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
    of cmFree:
      updateCamera(camera, Free)

    renderer.setFogDensity(if camMode == cmMap: 0.0f else: 0.0012f)
    renderer.setViewPos(camera.position)

    beginDrawing()
    clearBackground(skyColor)

    beginMode3D(camera)
    renderer.drawTerrainAndSea()
    drawSphere(sunPos, 8.0f, Yellow)

    # Draw resource node beacons
    for node in activeDef.resourceNodes:
      let hy = terra.heightAt(node.x, node.z)
      let col = nodeColor(node.resource)
      drawCylinder(Vector3(x: node.x, y: hy, z: node.z), 4.0f, 4.0f, 18.0f, 8, col)
      drawSphere(Vector3(x: node.x, y: hy + 22.0f, z: node.z), 6.0f, col)
    endMode3D()

    drawFPS(10, 10)
    drawText(&"Island: {activeDef.name} (seed {mapDef.seed}) | M/C Cam | O/Tab Overview | 1/2 Island | E CSV | F5/F6 Save",
             10, 34, 16, Darkblue)

    if activeDef.canSetSeed():
      drawText("Dev/Mod: [ / ] adjust seed", 10, 56, 15, Maroon)

    if showOverview:
      drawOverviewPanel(world, cat, islandDefs, 10, 84, 460, 420)

    if toastTimer > 0.0f:
      drawText(toastMsg, 10, getScreenHeight() - 32, 18, Darkgreen)

    endDrawing()

  closeWindow()

main()

