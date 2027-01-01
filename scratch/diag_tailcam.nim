## Reproduces cmTail rendering over terrain slopes and captures screenshots.
import std/[math, strformat, options, tables]
import raylib
import world/[terrain, terrain_render, island_data, vehicle_render]
import sim/[catalog, state]
import data/persistence

proc main() =
  let cat = loadCatalog("data/catalog.json")
  var islandDefs = loadIslandDefs("data/islands")
  var activeDef = islandDefs[IslandId("island_01")]
  let mapDef = activeDef.resolveMapDef(".")
  let terra = generate(mapDef)
  activeDef.resourceNodes = activeDef.findProceduralNodes(terra)

  var world = initWorld([activeDef])
  let isl = addr world.islands[activeDef.id]
  let n0 = activeDef.resourceNodes[0]
  discard isl[].spawnVehicle(cat, VehicleTypeId("truck"), n0.x + 14.0f, n0.z, 0.0f)

  initWindow(1280, 720, "Diag Tail Cam")
  setTargetFPS(60)
  var renderer = initTerrainRenderer(terra)
  var vr = initVehicleRenderer(cat)

  var camera = Camera3D(
    position: Vector3(x: 0, y: 100, z: 100),
    target: Vector3(x: 0, y: 0, z: 0),
    up: Vector3(x: 0, y: 1, z: 0),
    fovy: 45.0,
    projection: Perspective
  )

  # Find a nearby noticeable slope to drive toward.
  var maxS = 0.0f
  var bestX = n0.x + 14.0f
  var bestZ = n0.z
  for dz in -10..10:
    for dx in -10..10:
      let wx = n0.x + float32(dx * 8)
      let wz = n0.z + float32(dz * 8)
      let s = terra.slopeAt(wx, wz)
      if s > maxS and s < mapDef.rockSlope:
        maxS = s
        bestX = wx
        bestZ = wz
  echo &"Driving near slope={maxS:.3f} at ({bestX:.1f}, {bestZ:.1f}) h={terra.heightAt(bestX, bestZ):.2f}"
  isl[].vehicles[0].x = bestX
  isl[].vehicles[0].z = bestZ

  var frames = 0
  let dt = 0.016f
  while not windowShouldClose() and frames < 60:
    let veh = isl[].vehicles[0]
    let vDef = cat.getVehicle(veh.typeId)
    let pose = vr.getVehiclePose(terra, veh, vDef.scale)
    let backDist = 18.0f * (vDef.scale / 3.0f)
    let height = 10.0f * (vDef.scale / 3.0f)
    let desiredX = pose.pos.x - pose.flatFwd.x * backDist
    let desiredZ = pose.pos.z - pose.flatFwd.z * backDist
    let midX = (desiredX + pose.pos.x) * 0.5f
    let midZ = (desiredZ + pose.pos.z) * 0.5f
    let groundAtCam = terra.heightAt(desiredX, desiredZ)
    let groundAtMid = terra.heightAt(midX, midZ)
    let desiredY = max(pose.pos.y + height, max(groundAtCam + 4.0f, groundAtMid + 6.5f))
    camera.position = Vector3(x: desiredX, y: desiredY, z: desiredZ)
    camera.target = Vector3(x: pose.pos.x + pose.flatFwd.x * 6.0f, y: pose.pos.y + 2.5f, z: pose.pos.z + pose.flatFwd.z * 6.0f)
    camera.up = Vector3(x: 0, y: 1, z: 0)

    renderer.setFogDensity(0.0012f)
    renderer.setViewPos(camera.position)

    beginDrawing()
    clearBackground(Color(r: 158, g: 199, b: 235, a: 255))
    beginMode3D(camera)
    renderer.drawTerrainAndSea()
    vr.drawVehicle(cat, terra, veh, true, false, dt)
    endMode3D()
    drawText(&"frame={frames} up=({pose.up.x:.2f},{pose.up.y:.2f},{pose.up.z:.2f}) posY={pose.pos.y:.2f}", 12, 12, 18, Black)
    endDrawing()

    inc frames
    if frames == 30:
      takeScreenshot("scratch/diag_tailcam.png")
      echo &"frame={frames} pos=({pose.pos.x:.2f},{pose.pos.y:.2f},{pose.pos.z:.2f}) up=({pose.up.x:.2f},{pose.up.y:.2f},{pose.up.z:.2f}) fwd=({pose.fwd.x:.2f},{pose.fwd.y:.2f},{pose.fwd.z:.2f})"
      break

  vr.unloadVehicles()
  closeWindow()

main()

