## Data-driven game catalog (resources, recipes, buildings, tech tiers).
##
## Nim vs C#/SQL note:
## Instead of SQL lookup tables + C# wrapper classes, we define plain value
## `object`s and `distinct string` IDs. At compile time, Nim prevents passing
## an `IslandId` where a `ResourceId` is expected, with zero runtime overhead.
## At runtime, everything lives in flat `seq`s with index `Table`s built on load.

import std/[hashes, json, jsonutils, os, tables]

type
  ResourceId* = distinct string
  RecipeId* = distinct string
  BuildingId* = distinct string
  IslandId* = distinct string
  FactoryId* = distinct string
  VehicleTypeId* = distinct string
  VehicleId* = distinct string

template defineIdOps(T: typedesc) =
  proc `$`*(id: T): string {.borrow.}
  proc `==`*(a, b: T): bool {.borrow.}
  proc hash*(id: T): Hash = hash(string(id))
  proc toJsonHook*(id: T): JsonNode = newJString(string(id))
  proc fromJsonHook*(id: var T, n: JsonNode) = id = T(n.getStr())

defineIdOps(ResourceId)
defineIdOps(RecipeId)
defineIdOps(BuildingId)
defineIdOps(IslandId)
defineIdOps(FactoryId)
defineIdOps(VehicleTypeId)
defineIdOps(VehicleId)

type
  ResourceCategory* = enum
    rcRaw, rcComponent, rcConsumable, rcVessel

  BuildingKind* = enum
    bkExtractor, bkProcessor, bkDock, bkShipyard

  ItemStack* = object
    resource*: ResourceId
    qty*: float32

  ResourceDef* = object
    id*: ResourceId
    name*: string
    category*: ResourceCategory
    unit*: string ## e.g. "units", "crates", "hulls"

  RecipeDef* = object
    id*: RecipeId
    name*: string
    tier*: int
    cycleSeconds*: float32
    inputs*: seq[ItemStack]
    outputs*: seq[ItemStack]

  BuildingDef* = object
    id*: BuildingId
    name*: string
    kind*: BuildingKind
    tier*: int
    modelPath*: string
    scale*: float32
    buildCost*: seq[ItemStack]
    allowedRecipes*: seq[RecipeId]

  VehicleDef* = object
    id*: VehicleTypeId
    name*: string
    modelPath*: string
    scale*: float32
    driveable*: bool
    maxSpeed*: float32
    turnRateDeg*: float32
    bumperOffset*: float32
    bumperHeight*: float32

  CatalogData* = object
    ## On-disk JSON shape (clean, moddable, git-diffable).
    schemaVersion*: int
    resources*: seq[ResourceDef]
    recipes*: seq[RecipeDef]
    buildings*: seq[BuildingDef]
    vehicles*: seq[VehicleDef]

  Catalog* = object
    ## In-memory catalog with O(1) lookup indices built once from `CatalogData`.
    data*: CatalogData
    resourceIdx*: Table[ResourceId, int]
    recipeIdx*: Table[RecipeId, int]
    buildingIdx*: Table[BuildingId, int]
    vehicleIdx*: Table[VehicleTypeId, int]

proc buildCatalog*(data: CatalogData): Catalog =
  result.data = data
  result.resourceIdx = initTable[ResourceId, int]()
  result.recipeIdx = initTable[RecipeId, int]()
  result.buildingIdx = initTable[BuildingId, int]()
  result.vehicleIdx = initTable[VehicleTypeId, int]()
  for i, r in data.resources:
    result.resourceIdx[r.id] = i
  for i, r in data.recipes:
    result.recipeIdx[r.id] = i
  for i, b in data.buildings:
    result.buildingIdx[b.id] = i
  for i, v in data.vehicles:
    result.vehicleIdx[v.id] = i

proc loadCatalog*(path: string): Catalog =
  doAssert fileExists(path), "Catalog file not found: " & path
  var data: CatalogData
  data.fromJson(parseFile(path), Joptions(allowMissingKeys: true))
  buildCatalog(data)

proc saveCatalog*(cat: Catalog, path: string) =
  createDir(parentDir(path))
  writeFile(path, pretty(cat.data.toJson))

proc getResource*(cat: Catalog, id: ResourceId): ResourceDef =
  cat.data.resources[cat.resourceIdx[id]]

proc getRecipe*(cat: Catalog, id: RecipeId): RecipeDef =
  cat.data.recipes[cat.recipeIdx[id]]

proc getBuilding*(cat: Catalog, id: BuildingId): BuildingDef =
  cat.data.buildings[cat.buildingIdx[id]]

proc getVehicle*(cat: Catalog, id: VehicleTypeId): VehicleDef =
  cat.data.vehicles[cat.vehicleIdx[id]]

proc hasResource*(cat: Catalog, id: ResourceId): bool = id in cat.resourceIdx
proc hasRecipe*(cat: Catalog, id: RecipeId): bool = id in cat.recipeIdx
proc hasBuilding*(cat: Catalog, id: BuildingId): bool = id in cat.buildingIdx
proc hasVehicle*(cat: Catalog, id: VehicleTypeId): bool = id in cat.vehicleIdx

