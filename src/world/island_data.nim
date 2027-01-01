## Island level manifest — deliberately decoupled from `MapDef`.
##
## `mapFile` points to a terrain preset (like `maps/chapter1.json`), so terrain
## geometry can be tuned, shared, or modded independently of tech tiers,
## resource nodes, shipping routes, and level completion goals.

import std/[json, jsonutils, math, options, os, strformat]
import world/terrain
import sim/catalog

type
  ResourceNode* = object
    id*: string
    resource*: ResourceId
    x*: float32
    z*: float32
    richness*: float32 ## multiplier for extractor output (e.g. 1.0 = normal)
    radius*: float32

  ProceduralRule* = object
    ## Optional fallback rules used when generating nodes for a new/modded seed.
    resource*: ResourceId
    allowedSurfaces*: seq[Surface]
    minHeightRel*: float32 ## 0 = sea level, 1 = maxHeight
    maxSlope*: float32
    count*: int
    richness*: float32

  LevelGoal* = object
    deliveries*: seq[ItemStack]           ## total shipped to next island
    requiredOutputPerMin*: seq[ItemStack] ## sustained production target
    requireDock*: bool
    requireShip*: bool

  IslandDef* = object
    id*: IslandId
    name*: string
    mapFile*: string
    seedOverride*: Option[uint32]
    seedLocked*: bool
    tier*: int
    nextIslandId*: Option[IslandId]
    transitSeconds*: float32
    resourceNodes*: seq[ResourceNode]
    proceduralRules*: seq[ProceduralRule]
    goal*: LevelGoal

proc resolveMapDef*(def: IslandDef, baseDir = "."): MapDef =
  ## Load the referenced MapDef and apply `seedOverride` if present.
  let mapPath =
    if isAbsolute(def.mapFile): def.mapFile
    else: baseDir / def.mapFile
  result = loadMapDef(mapPath)
  if def.seedOverride.isSome:
    result.seed = def.seedOverride.get

proc loadIslandDef*(path: string): IslandDef =
  doAssert fileExists(path), "Island manifest not found: " & path
  result.fromJson(parseFile(path), Joptions(allowMissingKeys: true))

proc saveIslandDef*(def: IslandDef, path: string) =
  createDir(parentDir(path))
  writeFile(path, pretty(def.toJson))

proc validateNodes*(def: IslandDef, t: Terrain): seq[string] =
  ## Sanity-check every pinned resource node against the generated terrain.
  ## Useful in dev/mod mode whenever a seed or MapDef changes.
  let half = t.def.worldSize * 0.5f
  for node in def.resourceNodes:
    if abs(node.x) > half or abs(node.z) > half:
      result.add &"Node '{node.id}' ({node.x:.1f}, {node.z:.1f}) is outside map bounds (+/-{half:.1f})"
      continue
    let surf = t.surfaceAt(node.x, node.z)
    if surf in {sDeepWater, sShallows}:
      result.add &"Node '{node.id}' ({node.x:.1f}, {node.z:.1f}) is underwater ({surf})"
    elif surf == sCliff:
      result.add &"Node '{node.id}' ({node.x:.1f}, {node.z:.1f}) is on a cliff (slope {t.slopeAt(node.x, node.z):.2f})"

proc canSetSeed*(def: IslandDef): bool =
  ## Compile-time gate: dev/mod builds always allow seed editing;
  ## release builds respect `seedLocked`.
  when defined(devTools) or defined(allowMods):
    true
  else:
    not def.seedLocked

proc findProceduralNodes*(def: IslandDef, t: Terrain): seq[ResourceNode] =
  ## Deterministically scan valid terrain cells for any `proceduralRules`.
  let half = t.def.worldSize * 0.5f
  var rngState = uint64(t.def.seed) xor 0xA0761D6478BD642F'u64
  proc nextU(): uint64 =
    rngState += 0x9E3779B97F4A7C15'u64
    var z = rngState
    z = (z xor (z shr 30)) * 0xBF58476D1CE4E5B9'u64
    z = (z xor (z shr 27)) * 0x94D049BB133111EB'u64
    z xor (z shr 31)

  for rule in def.proceduralRules:
    var candidates: seq[(float32, float32)]
    for gz in countup(4, t.n - 5, 4):
      for gx in countup(4, t.n - 5, 4):
        let wx = float32(gx) * t.cellSize - half
        let wz = float32(gz) * t.cellSize - half
        let rel = (t.heightAt(wx, wz) - t.def.seaLevel) / max(t.def.maxHeight, 1.0f)
        if rel < rule.minHeightRel: continue
        if t.slopeAt(wx, wz) > rule.maxSlope: continue
        if rule.allowedSurfaces.len > 0 and t.surfaceAt(wx, wz) notin rule.allowedSurfaces:
          continue
        candidates.add (wx, wz)

    let wanted = min(rule.count, candidates.len)
    for idx in 0..<wanted:
      let pick = int(nextU() mod uint64(candidates.len))
      let (wx, wz) = candidates[pick]
      candidates.del(pick)
      result.add ResourceNode(
        id: &"{def.id}_{rule.resource}_{idx + 1}",
        resource: rule.resource,
        x: round(wx * 10) / 10,
        z: round(wz * 10) / 10,
        richness: if rule.richness > 0: rule.richness else: 1.0f,
        radius: 8.0f
      )
