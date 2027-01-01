## Headless game state & simulation (inventory, factories, shipping, goals).
##
## Nim vs C#/SQL note:
## - No ORM, no DbContext, no class inheritance hierarchies.
## - Everything is flat value `object`s in `seq` / `Table`, so saving a game is
##   just serializing `WorldState` to JSON, and testing a 10-minute economy run
##   takes a few milliseconds with no database or graphics window.

import std/[options, tables]
import sim/catalog
import world/island_data

const CurrentSaveVersion* = 1

type
  FactoryStatus* = enum
    fsRunning, fsStarved, fsIdle

  Inventory* = object
    stored*: Table[ResourceId, float32]
    produced*: Table[ResourceId, float32]
    consumed*: Table[ResourceId, float32]

  Factory* = object
    id*: FactoryId
    buildingId*: BuildingId
    recipeId*: RecipeId
    level*: int
    nodeId*: Option[string]
    x*: float32
    z*: float32
    progress*: float32
    status*: FactoryStatus
    efficiency*: float32

  Vehicle* = object
    id*: VehicleId
    typeId*: VehicleTypeId
    x*: float32
    z*: float32
    yawDeg*: float32
    speed*: float32
    driveable*: bool

  Shipment* = object
    fromIsland*: IslandId
    toIsland*: IslandId
    resource*: ResourceId
    qty*: float32
    remainingSeconds*: float32
    totalSeconds*: float32

  IslandState* = object
    id*: IslandId
    unlocked*: bool
    completed*: bool
    hasDock*: bool
    shipsBuilt*: int
    inventory*: Inventory
    factories*: seq[Factory]
    vehicles*: seq[Vehicle]
    activeVehicleId*: Option[VehicleId]
    delivered*: Table[ResourceId, float32]

  WorldState* = object
    saveVersion*: int
    elapsedSeconds*: float64
    activeIslandId*: IslandId
    islandOrder*: seq[IslandId]
    islands*: Table[IslandId, IslandState]
    inTransit*: seq[Shipment]

  ResourceRate* = object
    resource*: ResourceId
    inputPerMin*: float32
    outputPerMin*: float32

# ---------------------------------------------------------------- Inventory
func initInventory*(): Inventory =
  Inventory(
    stored: initTable[ResourceId, float32](),
    produced: initTable[ResourceId, float32](),
    consumed: initTable[ResourceId, float32]()
  )

func stockOf*(inv: Inventory, res: ResourceId): float32 =
  inv.stored.getOrDefault(res, 0.0f)

func producedOf*(inv: Inventory, res: ResourceId): float32 =
  inv.produced.getOrDefault(res, 0.0f)

func consumedOf*(inv: Inventory, res: ResourceId): float32 =
  inv.consumed.getOrDefault(res, 0.0f)

proc addStock*(inv: var Inventory, res: ResourceId, qty: float32, trackProduced = true) =
  if qty <= 0.0f: return
  inv.stored[res] = inv.stockOf(res) + qty
  if trackProduced:
    inv.produced[res] = inv.producedOf(res) + qty

func canAfford*(inv: Inventory, cost: openArray[ItemStack]): bool =
  for stack in cost:
    if inv.stockOf(stack.resource) < stack.qty:
      return false
  true

proc tryConsume*(inv: var Inventory, cost: openArray[ItemStack]): bool =
  if not inv.canAfford(cost): return false
  for stack in cost:
    inv.stored[stack.resource] = inv.stockOf(stack.resource) - stack.qty
    inv.consumed[stack.resource] = inv.consumedOf(stack.resource) + stack.qty
  true

# ---------------------------------------------------------------- World init
proc initIslandState*(def: IslandDef, unlocked: bool): IslandState =
  IslandState(
    id: def.id,
    unlocked: unlocked,
    completed: false,
    hasDock: false,
    shipsBuilt: 0,
    inventory: initInventory(),
    factories: @[],
    vehicles: @[],
    activeVehicleId: none(VehicleId),
    delivered: initTable[ResourceId, float32]()
  )

proc initWorld*(islandDefs: openArray[IslandDef]): WorldState =
  result.saveVersion = CurrentSaveVersion
  result.elapsedSeconds = 0.0
  result.islands = initTable[IslandId, IslandState]()
  result.inTransit = @[]
  for i, def in islandDefs:
    result.islandOrder.add def.id
    result.islands[def.id] = initIslandState(def, unlocked = (i == 0))
    if i == 0:
      result.activeIslandId = def.id

# ---------------------------------------------------------------- Actions
proc placeFactory*(isl: var IslandState, cat: Catalog, def: IslandDef,
                   buildingId: BuildingId, recipeId: RecipeId,
                   x, z: float32, nodeId = none(string)): bool =
  if not cat.hasBuilding(buildingId) or not cat.hasRecipe(recipeId): return false
  let bDef = cat.getBuilding(buildingId)
  if recipeId notin bDef.allowedRecipes: return false
  if not isl.inventory.tryConsume(bDef.buildCost): return false

  var eff = 1.0f
  if nodeId.isSome:
    let target = nodeId.get
    for n in def.resourceNodes:
      if n.id == target:
        eff = max(n.richness, 0.1f)
        break

  let nextIdx = isl.factories.len + 1
  isl.factories.add Factory(
    id: FactoryId(string(isl.id) & "_f" & $nextIdx),
    buildingId: buildingId,
    recipeId: recipeId,
    level: 1,
    nodeId: nodeId,
    x: x,
    z: z,
    progress: 0.0f,
    status: fsIdle,
    efficiency: eff
  )
  true

# ---------------------------------------------------------------- Vehicles
proc spawnVehicle*(isl: var IslandState, cat: Catalog, typeId: VehicleTypeId,
                   x, z: float32, yawDeg = 0.0f): Option[VehicleId] =
  if not cat.hasVehicle(typeId): return none(VehicleId)
  let vDef = cat.getVehicle(typeId)
  let vid = VehicleId(string(isl.id) & "_v" & $(isl.vehicles.len + 1))
  isl.vehicles.add Vehicle(
    id: vid,
    typeId: typeId,
    x: x,
    z: z,
    yawDeg: yawDeg,
    speed: 0.0f,
    driveable: vDef.driveable
  )
  if vDef.driveable and isl.activeVehicleId.isNone:
    isl.activeVehicleId = some(vid)
  some(vid)

func findVehicleIndex*(isl: IslandState, id: VehicleId): int =
  for i, v in isl.vehicles:
    if v.id == id: return i
  -1

func activeVehicleIndex*(isl: IslandState): int =
  if isl.activeVehicleId.isSome:
    let idx = isl.findVehicleIndex(isl.activeVehicleId.get)
    if idx >= 0 and isl.vehicles[idx].driveable:
      return idx
  for i, v in isl.vehicles:
    if v.driveable: return i
  -1

proc selectVehicle*(isl: var IslandState, id: VehicleId): bool =
  let idx = isl.findVehicleIndex(id)
  if idx < 0 or not isl.vehicles[idx].driveable: return false
  let prev = isl.activeVehicleIndex
  if prev >= 0 and prev != idx:
    isl.vehicles[prev].speed = 0.0f
  isl.activeVehicleId = some(id)
  true

proc cycleDriveableVehicle*(isl: var IslandState): Option[VehicleId] =
  ## Selects the next driveable vehicle regardless of proximity (used in map view).
  if isl.vehicles.len == 0: return none(VehicleId)
  let cur = isl.activeVehicleIndex
  let startIdx = if cur >= 0: cur else: -1
  for step in 1 .. isl.vehicles.len:
    let idx = (startIdx + step) mod isl.vehicles.len
    if isl.vehicles[idx].driveable:
      discard isl.selectVehicle(isl.vehicles[idx].id)
      return some(isl.vehicles[idx].id)
  none(VehicleId)

func nearestOtherDriveable*(isl: IslandState, maxDist: float32): int =
  ## Returns index of the closest other driveable vehicle within `maxDist`, or -1.
  let cur = isl.activeVehicleIndex
  if cur < 0: return -1
  let cx = isl.vehicles[cur].x
  let cz = isl.vehicles[cur].z
  var bestIdx = -1
  var bestDistSq = maxDist * maxDist
  for i, v in isl.vehicles:
    if i == cur or not v.driveable: continue
    let dx = v.x - cx
    let dz = v.z - cz
    let dSq = dx * dx + dz * dz
    if dSq <= bestDistSq:
      bestDistSq = dSq
      bestIdx = i
  bestIdx

proc buildDock*(isl: var IslandState, cat: Catalog, dockBuildingId: BuildingId): bool =
  if isl.hasDock or not cat.hasBuilding(dockBuildingId): return false
  let bDef = cat.getBuilding(dockBuildingId)
  if bDef.kind != bkDock: return false
  if not isl.inventory.tryConsume(bDef.buildCost): return false
  isl.hasDock = true
  true

proc buildShip*(isl: var IslandState, cat: Catalog, shipyardId: BuildingId,
                shipRecipeId: RecipeId): bool =
  if not isl.hasDock: return false
  if not cat.hasBuilding(shipyardId) or not cat.hasRecipe(shipRecipeId): return false
  let rDef = cat.getRecipe(shipRecipeId)
  if not isl.inventory.tryConsume(rDef.inputs): return false
  isl.shipsBuilt += 1
  for outStack in rDef.outputs:
    isl.inventory.addStock(outStack.resource, outStack.qty)
  true

proc dispatchShipment*(world: var WorldState, def: IslandDef,
                       res: ResourceId, qty: float32): bool =
  if def.nextIslandId.isNone or qty <= 0.0f: return false
  if def.id notin world.islands: return false
  let src = addr world.islands[def.id]
  if not src.hasDock or src.shipsBuilt <= 0: return false
  if not src.inventory.tryConsume([ItemStack(resource: res, qty: qty)]):
    return false
  let transit = max(def.transitSeconds, 0.1f)
  world.inTransit.add Shipment(
    fromIsland: def.id,
    toIsland: def.nextIslandId.get,
    resource: res,
    qty: qty,
    remainingSeconds: transit,
    totalSeconds: transit
  )
  src.delivered[res] = src.delivered.getOrDefault(res, 0.0f) + qty
  true

# ---------------------------------------------------------------- Metrics
func ratesPerMin*(isl: IslandState, cat: Catalog): Table[ResourceId, ResourceRate] =
  ## Active production/consumption rates per minute across all factories on an island.
  result = initTable[ResourceId, ResourceRate]()
  for f in isl.factories:
    if f.status != fsRunning: continue
    if not cat.hasRecipe(f.recipeId): continue
    let recipe = cat.getRecipe(f.recipeId)
    if recipe.cycleSeconds <= 0.0f: continue
    let cyclesPerMin = (60.0f / recipe.cycleSeconds) * f.efficiency * float32(f.level)
    for inp in recipe.inputs:
      var r = result.getOrDefault(inp.resource, ResourceRate(resource: inp.resource))
      r.inputPerMin += inp.qty * cyclesPerMin
      result[inp.resource] = r
    for outp in recipe.outputs:
      var r = result.getOrDefault(outp.resource, ResourceRate(resource: outp.resource))
      r.outputPerMin += outp.qty * cyclesPerMin
      result[outp.resource] = r

func isGoalMet*(isl: IslandState, def: IslandDef, cat: Catalog): bool =
  if def.goal.requireDock and not isl.hasDock: return false
  if def.goal.requireShip and isl.shipsBuilt <= 0: return false
  for req in def.goal.deliveries:
    if isl.delivered.getOrDefault(req.resource, 0.0f) < req.qty:
      return false
  if def.goal.requiredOutputPerMin.len > 0:
    let rates = isl.ratesPerMin(cat)
    for req in def.goal.requiredOutputPerMin:
      if rates.getOrDefault(req.resource, ResourceRate(resource: req.resource)).outputPerMin < req.qty:
        return false
  true

# ---------------------------------------------------------------- Simulation tick
proc tick*(world: var WorldState, cat: Catalog,
           islandDefs: Table[IslandId, IslandDef], dt: float32) =
  if dt <= 0.0f: return
  world.elapsedSeconds += float64(dt)

  # 1. Advance factories on every unlocked island.
  for islId in world.islandOrder:
    if islId notin world.islands: continue
    let isl = addr world.islands[islId]
    if not isl.unlocked: continue
    for f in isl.factories.mitems:
      if not cat.hasRecipe(f.recipeId):
        f.status = fsIdle
        continue
      let recipe = cat.getRecipe(f.recipeId)
      let speed = f.efficiency * float32(f.level)
      let cycle = max(recipe.cycleSeconds, 0.05f)

      # If starting a new cycle, pull inputs atomically.
      if f.progress == 0.0f and recipe.inputs.len > 0:
        if not isl.inventory.tryConsume(recipe.inputs):
          f.status = fsStarved
          continue

      f.status = fsRunning
      f.progress += (dt * speed) / cycle
      while f.progress >= 1.0f:
        for outStack in recipe.outputs:
          isl.inventory.addStock(outStack.resource, outStack.qty)
        f.progress -= 1.0f
        if recipe.inputs.len > 0:
          if not isl.inventory.tryConsume(recipe.inputs):
            f.progress = 0.0f
            f.status = fsStarved
            break

  # 2. Advance inter-island shipments.
  var i = 0
  while i < world.inTransit.len:
    world.inTransit[i].remainingSeconds -= dt
    if world.inTransit[i].remainingSeconds <= 0.0f:
      let s = world.inTransit[i]
      if s.toIsland in world.islands:
        world.islands[s.toIsland].inventory.addStock(s.resource, s.qty, trackProduced = false)
      world.inTransit.del(i)
    else:
      inc i

  # 3. Evaluate level goals and unlock next island.
  for islId in world.islandOrder:
    if islId notin world.islands or islId notin islandDefs: continue
    let def = islandDefs[islId]
    let isl = addr world.islands[islId]
    if isl.unlocked and not isl.completed and isl[].isGoalMet(def, cat):
      isl.completed = true
      if def.nextIslandId.isSome:
        let nextId = def.nextIslandId.get
        if nextId in world.islands:
          world.islands[nextId].unlocked = true
