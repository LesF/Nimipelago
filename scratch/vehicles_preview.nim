## Quick preview & bounding-box inspector for vehicle GLB models.
##
## Run interactively:
##   nim c -r scratch/vehicles_preview.nim
## Run headless screenshot capture:
##   nim c -r scratch/vehicles_preview.nim --screenshot

import std/[math, os, strformat]
import raylib

type VehicleEntry = object
  name: string
  path: string
  driveable: bool
  model: Model
  bbox: BoundingBox

proc main() =
  let screenshotOnly = "--screenshot" in commandLineParams()
  const
    ScreenW = 1280
    ScreenH = 720
    SpacingX = 4.2f
    SpacingZ = 5.5f

  initWindow(ScreenW, ScreenH, "Nimipelago - Vehicle Preview")
  setTargetFPS(60)

  var entries = @[
    VehicleEntry(name: "delivery", path: "assets/Car Kit/Models/GLB format/delivery.glb",
        driveable: true),
    VehicleEntry(name: "delivery-flat", path: "assets/Car Kit/Models/GLB format/delivery-flat.glb",
        driveable: true),
    VehicleEntry(name: "truck", path: "assets/Car Kit/Models/GLB format/truck.glb",
        driveable: true),
    VehicleEntry(name: "truck-flat", path: "assets/Car Kit/Models/GLB format/truck-flat.glb",
        driveable: true),
    VehicleEntry(name: "tractor", path: "assets/Car Kit/Models/GLB format/tractor.glb",
        driveable: false),
    VehicleEntry(name: "tractor-shovel",
        path: "assets/Car Kit/Models/GLB format/tractor-shovel.glb",
        driveable: false),
  ]

  for e in entries.mitems:
    doAssert fileExists(e.path), "Missing model: " & e.path
    e.model = loadModel(e.path)
    e.bbox = getModelBoundingBox(e.model)
    let sx = e.bbox.max.x - e.bbox.min.x
    let sy = e.bbox.max.y - e.bbox.min.y
    let sz = e.bbox.max.z - e.bbox.min.z
    echo &"{e.name:<16} driveable={e.driveable:<5} meshes={e.model.meshCount} mats={e.model.materialCount} " &
         &"size=({sx:.2f}, {sy:.2f}, {sz:.2f}) minY={e.bbox.min.y:.2f} maxZ={e.bbox.max.z:.2f}"

  # Arrange in 2 rows: front row (4 drivable), back row (2 non-drivable centered)
  proc slotPos(idx: int): Vector3 =
    if idx < 4:
      let col = float32(idx) - 1.5f
      Vector3(x: col * SpacingX, y: 0.0f, z: SpacingZ * 0.5f)
    else:
      let col = float32(idx - 4) - 0.5f
      Vector3(x: col * SpacingX * 1.15f, y: 0.0f, z: -SpacingZ * 0.5f)

  var yaw: float32 = 30.0f
  var pitch: float32 = 28.0f
  var dist: float32 = 16.5f
  var frames = 0

  var camera = Camera3D(
    position: Vector3(x: 8.0, y: 8.0, z: 14.0),
    target: Vector3(x: 0.0, y: 0.8, z: 0.0),
    up: Vector3(x: 0.0, y: 1.0, z: 0.0),
    fovy: 42.0,
    projection: Perspective
  )

  while not windowShouldClose():
    let dt = getFrameTime()
    if not screenshotOnly:
      if isKeyDown(Left) or isKeyDown(A): yaw -= 60.0f * dt
      if isKeyDown(Right) or isKeyDown(D): yaw += 60.0f * dt
      if isKeyDown(Up) or isKeyDown(W): pitch = clamp(pitch + 45.0f * dt, 10.0f, 80.0f)
      if isKeyDown(Down) or isKeyDown(S): pitch = clamp(pitch - 45.0f * dt,
          10.0f, 80.0f)
      let wheel = getMouseWheelMove()
      if wheel != 0.0f:
        dist = clamp(dist - wheel * 1.2f, 5.0f, 35.0f)

    let yr = yaw * (PI / 180.0f)
    let pr = pitch * (PI / 180.0f)
    let horiz = cos(pr) * dist
    camera.position = Vector3(
      x: sin(yr) * horiz,
      y: 0.8f + sin(pr) * dist,
      z: cos(yr) * horiz
    )

    beginDrawing()
    clearBackground(Color(r: 222, g: 232, b: 242, a: 255))

    beginMode3D(camera)
    drawGrid(20, 1.0f)

    # Small Z+ forward axis arrow at origin so we can confirm model facing
    drawLine3D(Vector3(x: 0, y: 0.05, z: 0), Vector3(x: 0, y: 0.05, z: 1.5), Blue)
    drawLine3D(Vector3(x: 0, y: 0.05, z: 0), Vector3(x: 1.5, y: 0.05, z: 0), Red)

    for i in 0 ..< entries.len:
      let p = slotPos(i)
      let padCol = if entries[i].driveable: Color(r: 60, g: 175, b: 90, a: 255)
                   else: Color(r: 215, g: 155, b: 55, a: 255)
      drawCylinder(Vector3(x: p.x, y: -0.02, z: p.z), 1.6f, 1.6f, 0.06f, 24, padCol)
      drawModel(entries[i].model, Vector3(x: p.x, y: -entries[i].bbox.min.y,
          z: p.z), 1.0f, White)
    endMode3D()

    # 2D labels projected above each vehicle
    for i in 0 ..< entries.len:
      let p = slotPos(i)
      let top = Vector3(x: p.x, y: (entries[i].bbox.max.y - entries[
          i].bbox.min.y) + 0.55f, z: p.z)
      let sp = getWorldToScreen(top, camera)
      let label = entries[i].name
      let tag = if entries[i].driveable: "DRIVEABLE" else: "NON-DRIVABLE"
      let tagCol = if entries[i].driveable: Color(r: 25, g: 115, b: 45, a: 255)
                   else: Color(r: 155, g: 95, b: 15, a: 255)
      let lw = measureText(label, 18)
      let tw = measureText(tag, 12)
      drawRectangle(int32(sp.x) - lw div 2 - 6, int32(sp.y) - 24, lw + 12, 38,
          Color(r: 255, g: 255, b: 255, a: 210))
      drawText(label, int32(sp.x) - lw div 2, int32(sp.y) - 21, 18, Black)
      drawText(tag, int32(sp.x) - tw div 2, int32(sp.y) - 1, 12, tagCol)

    drawText("Vehicle Models Preview | Green = Driveable, Amber = Non-drivable | Arrows/WASD orbit, Scroll zoom",
             14, 14, 18, Darkblue)
    drawText("Axes at center: +X Red, +Z Blue", 14, 38, 15, Darkgray)
    endDrawing()

    inc frames
    if screenshotOnly and frames >= 3:
      takeScreenshot("scratch/vehicles_preview.png")
      break

  entries.setLen(0)
  closeWindow()

main()
