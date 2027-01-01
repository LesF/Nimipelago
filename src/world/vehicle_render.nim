## Vehicle model cache and terrain-aligned rendering helpers.

import std/[math, os, tables]
import raylib
import sim/[catalog, state]
import world/terrain

type
  VehiclePose* = object
    pos*: Vector3
    right*: Vector3
    up*: Vector3
    fwd*: Vector3
    flatFwd*: Vector3

  VehicleAsset* = object
    model*: Model
    halfL*: float32
    halfW*: float32

  VehicleRenderer* = object
    assets*: Table[VehicleTypeId, VehicleAsset]
    smoothedNormals*: Table[VehicleId, Vector3]

proc `+`(a, b: Vector3): Vector3 = Vector3(x: a.x + b.x, y: a.y + b.y, z: a.z + b.z)
proc `-`(a, b: Vector3): Vector3 = Vector3(x: a.x - b.x, y: a.y - b.y, z: a.z - b.z)
proc `*`(v: Vector3, s: float32): Vector3 = Vector3(x: v.x * s, y: v.y * s,
    z: v.z * s)

proc cross(a, b: Vector3): Vector3 =
  Vector3(
    x: a.y * b.z - a.z * b.y,
    y: a.z * b.x - a.x * b.z,
    z: a.x * b.y - a.y * b.x
  )

proc length(v: Vector3): float32 = sqrt(v.x * v.x + v.y * v.y + v.z * v.z)

proc normalize(v: Vector3): Vector3 =
  let l = v.length
  if l > 0.00001f: v * (1.0f / l) else: Vector3(x: 0.0f, y: 1.0f, z: 0.0f)

proc lerpVec(a, b: Vector3, t: float32): Vector3 =
  normalize(a * (1.0f - t) + b * t)

proc makeOrientationMatrix(right, up, fwd: Vector3): Matrix =
  Matrix(
    m0: right.x, m4: up.x, m8: fwd.x, m12: 0.0f,
    m1: right.y, m5: up.y, m9: fwd.y, m13: 0.0f,
    m2: right.z, m6: up.z, m10: fwd.z, m14: 0.0f,
    m3: 0.0f, m7: 0.0f, m11: 0.0f, m15: 1.0f
  )

proc initVehicleRenderer*(cat: Catalog): VehicleRenderer =
  result.assets = initTable[VehicleTypeId, VehicleAsset]()
  result.smoothedNormals = initTable[VehicleId, Vector3]()
  for vDef in cat.data.vehicles:
    if fileExists(vDef.modelPath):
      var m = loadModel(vDef.modelPath)
      let bbox = getModelBoundingBox(m)
      let halfW = max(abs(bbox.min.x), abs(bbox.max.x))
      let halfL = max(abs(bbox.min.z), abs(bbox.max.z))
      result.assets[vDef.id] = VehicleAsset(model: m, halfL: halfL, halfW: halfW)

proc unloadVehicles*(vr: var VehicleRenderer) =
  ## Must be called before `closeWindow()` so OpenGL destructors run with a valid context.
  vr.assets.clear()
  vr.smoothedNormals.clear()

proc sampleVehiclePose*(terra: Terrain, x, z, yawDeg, scale: float32,
                        halfLUnscaled = 1.625f, halfWUnscaled = 0.75f,
                        overrideUp = Vector3(x: 0.0f, y: 0.0f,
                            z: 0.0f)): VehiclePose =
  ## Samples the model's actual footprint corners + center + front/back midpoints
  ## and ensures no part of the chassis sinks beneath ridges or slope troughs.
  let yawRad = yawDeg * (PI / 180.0f)
  let flatFwd = Vector3(x: sin(yawRad), y: 0.0f, z: cos(yawRad))
  let flatRight = Vector3(x: cos(yawRad), y: 0.0f, z: -sin(yawRad))

  let halfL = halfLUnscaled * scale
  let halfW = halfWUnscaled * scale

  let pFL2 = Vector3(x: x, y: 0.0f, z: z) + flatFwd * halfL - flatRight * halfW
  let pFR2 = Vector3(x: x, y: 0.0f, z: z) + flatFwd * halfL + flatRight * halfW
  let pBL2 = Vector3(x: x, y: 0.0f, z: z) - flatFwd * halfL - flatRight * halfW
  let pBR2 = Vector3(x: x, y: 0.0f, z: z) - flatFwd * halfL + flatRight * halfW

  let hC = terra.heightAt(x, z)
  let hFL = terra.heightAt(pFL2.x, pFL2.z)
  let hFR = terra.heightAt(pFR2.x, pFR2.z)
  let hBL = terra.heightAt(pBL2.x, pBL2.z)
  let hBR = terra.heightAt(pBR2.x, pBR2.z)

  let rawUp =
    if overrideUp.length > 0.5f:
      normalize(overrideUp)
    else:
      let pFL = Vector3(x: pFL2.x, y: hFL, z: pFL2.z)
      let pFR = Vector3(x: pFR2.x, y: hFR, z: pFR2.z)
      let pBL = Vector3(x: pBL2.x, y: hBL, z: pBL2.z)
      let pBR = Vector3(x: pBR2.x, y: hBR, z: pBR2.z)
      let n1 = cross(pFL - pBL, pFR - pBL)
      let n2 = cross(pBR - pFR, pBL - pFR)
      var n = normalize(n1 + n2)
      if n.y < 0.0f: n = n * -1.0f
      n

  let right = normalize(cross(rawUp, flatFwd))
  let fwd = normalize(cross(right, rawUp))

  # Compute exact minimum groundY so the tilted chassis clears every sampled point.
  let baseY = (hFL + hFR + hBL + hBR) * 0.25f
  var groundY = max(baseY, hC)
  let probes = [
    (0.0f, halfL), (0.0f, -halfL),
    (-halfW, halfL), (halfW, halfL),
    (-halfW, -halfL), (halfW, -halfL),
    (-halfW, 0.0f), (halfW, 0.0f),
    (0.0f, 0.0f)
  ]
  for (lx, lz) in probes:
    let wx = x + right.x * lx + fwd.x * lz
    let wz = z + right.z * lx + fwd.z * lz
    let dy = right.y * lx + fwd.y * lz
    let reqY = terra.heightAt(wx, wz) - dy
    if reqY > groundY:
      groundY = reqY

  VehiclePose(
    pos: Vector3(x: x, y: groundY + 0.08f, z: z),
    right: right,
    up: rawUp,
    fwd: fwd,
    flatFwd: flatFwd
  )

proc assetBounds(vr: VehicleRenderer, typeId: VehicleTypeId): (float32, float32) =
  if typeId in vr.assets:
    (vr.assets[typeId].halfL, vr.assets[typeId].halfW)
  else:
    (1.625f, 0.75f)

proc updateVehiclePose*(vr: var VehicleRenderer, terra: Terrain,
                        v: Vehicle, scale, dt: float32): VehiclePose =
  let (hl, hw) = vr.assetBounds(v.typeId)
  let raw = sampleVehiclePose(terra, v.x, v.z, v.yawDeg, scale, hl, hw)
  let smoothed =
    if v.id in vr.smoothedNormals:
      lerpVec(vr.smoothedNormals[v.id], raw.up, clamp(10.0f * dt, 0.0f, 1.0f))
    else:
      raw.up
  vr.smoothedNormals[v.id] = smoothed
  sampleVehiclePose(terra, v.x, v.z, v.yawDeg, scale, hl, hw,
      overrideUp = smoothed)

proc getVehiclePose*(vr: VehicleRenderer, terra: Terrain,
                     v: Vehicle, scale: float32): VehiclePose =
  let (hl, hw) = vr.assetBounds(v.typeId)
  let up = vr.smoothedNormals.getOrDefault(v.id, Vector3(x: 0.0f, y: 0.0f, z: 0.0f))
  sampleVehiclePose(terra, v.x, v.z, v.yawDeg, scale, hl, hw, overrideUp = up)

proc drawVehicle*(vr: var VehicleRenderer, cat: Catalog, terra: Terrain,
                  v: Vehicle, isActive: bool, isNearbyTarget: bool, dt: float32) =
  if not cat.hasVehicle(v.typeId) or v.typeId notin vr.assets: return
  let vDef = cat.getVehicle(v.typeId)
  let pose = vr.updateVehiclePose(terra, v, vDef.scale, dt)

  var m = addr vr.assets[v.typeId].model
  m.transform = makeOrientationMatrix(pose.right, pose.up, pose.fwd)
  drawModel(m[], pose.pos, vDef.scale, White)

  # Subtle ground marker ring
  let ringY = pose.pos.y + 0.25f
  let ringRadius = max(vr.assets[v.typeId].halfL, vr.assets[v.typeId].halfW) *
      vDef.scale * 1.15f
  if isActive:
    drawCylinderWires(Vector3(x: pose.pos.x, y: ringY, z: pose.pos.z),
                      ringRadius, ringRadius, 0.2f, 20, Lime)
  elif isNearbyTarget:
    drawCylinderWires(Vector3(x: pose.pos.x, y: ringY, z: pose.pos.z),
                      ringRadius, ringRadius, 0.2f, 20, Yellow)
  elif not v.driveable:
    drawCylinderWires(Vector3(x: pose.pos.x, y: ringY, z: pose.pos.z),
                      ringRadius * 0.85f, ringRadius * 0.85f, 0.2f, 16, Orange)
