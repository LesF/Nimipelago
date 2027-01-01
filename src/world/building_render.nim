## Building model cache and terrain-placement rendering helpers.

import std/[os, tables]
import raylib
import sim/[catalog, state]
import world/terrain

type
  BuildingAsset = object
    model: Model
    minY: float32

  BuildingRenderer* = object
    assets: Table[BuildingId, BuildingAsset]

proc initBuildingRenderer*(cat: Catalog): BuildingRenderer =
  result.assets = initTable[BuildingId, BuildingAsset]()
  for bDef in cat.data.buildings:
    if bDef.modelPath.len > 0 and fileExists(bDef.modelPath):
      var m = loadModel(bDef.modelPath)
      let bbox = getModelBoundingBox(m)
      result.assets[bDef.id] = BuildingAsset(model: m, minY: bbox.min.y)

proc unloadBuildings*(br: var BuildingRenderer) =
  ## Must be called before `closeWindow()` so OpenGL destructors run with a valid context.
  br.assets.clear()

proc drawFactory*(br: BuildingRenderer, cat: Catalog, terra: Terrain, f: Factory) =
  if not cat.hasBuilding(f.buildingId): return
  let bDef = cat.getBuilding(f.buildingId)
  let hy = terra.heightAt(f.x, f.z)
  if f.buildingId in br.assets:
    let scale = if bDef.scale > 0.0f: bDef.scale else: 1.0f
    let asset = addr br.assets[f.buildingId]
    drawModel(asset.model,
              Vector3(x: f.x, y: hy - asset.minY * scale, z: f.z),
              scale, White)
  else:
    # Fallback box placeholder for buildings without a GLB model yet (e.g. dock/shipyard).
    drawCube(Vector3(x: f.x, y: hy + 4.0f, z: f.z), 8.0f, 8.0f, 8.0f, Lightgray)
    drawCubeWires(Vector3(x: f.x, y: hy + 4.0f, z: f.z), 8.0f, 8.0f, 8.0f, Darkgray)

