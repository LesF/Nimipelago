## LibreOffice Calc–friendly CSV export (zero external dependencies).
##
## Exports four clean relational CSV files into a target directory:
##   - summary.csv     (one row per island: tier, unlocked, completed, dock, ships)
##   - inventories.csv (per-island resource stock, produced, consumed, active rates)
##   - factories.csv   (per-island factory list, recipe, status, efficiency)
##   - shipments.csv   (currently in-transit inter-island cargo)

import std/[options, os, strformat, strutils, tables]
import sim/[catalog, state]
import world/island_data

proc csvEscape(s: string): string =
  if s.contains(',') or s.contains('"') or s.contains('\n'):
    "\"" & s.replace("\"", "\"\"") & "\""
  else:
    s

proc exportWorldCsv*(world: WorldState, cat: Catalog,
                     islandDefs: Table[IslandId, IslandDef],
                     outDir: string) =
  createDir(outDir)

  # 1. summary.csv
  var summary = "island_id,name,tier,unlocked,completed,has_dock,ships_built,factory_count,next_island\n"
  for islId in world.islandOrder:
    if islId notin world.islands: continue
    let isl = world.islands[islId]
    let def = islandDefs.getOrDefault(islId)
    let nextId = if def.nextIslandId.isSome: string(def.nextIslandId.get) else: ""
    summary.add &"{csvEscape(string(isl.id))},{csvEscape(def.name)},{def.tier}," &
                &"{isl.unlocked},{isl.completed},{isl.hasDock},{isl.shipsBuilt}," &
                &"{isl.factories.len},{csvEscape(nextId)}\n"
  writeFile(outDir / "summary.csv", summary)

  # 2. inventories.csv
  var invCsv = "island_id,resource_id,resource_name,stored,produced_total,consumed_total,delivered,input_per_min,output_per_min,net_per_min\n"
  for islId in world.islandOrder:
    if islId notin world.islands: continue
    let isl = world.islands[islId]
    let rates = isl.ratesPerMin(cat)
    for resDef in cat.data.resources:
      let stored = isl.inventory.stockOf(resDef.id)
      let prod = isl.inventory.producedOf(resDef.id)
      let cons = isl.inventory.consumedOf(resDef.id)
      let deliv = isl.delivered.getOrDefault(resDef.id, 0.0f)
      let r = rates.getOrDefault(resDef.id, ResourceRate(resource: resDef.id))
      let net = r.outputPerMin - r.inputPerMin
      if stored == 0 and prod == 0 and cons == 0 and deliv == 0 and r.inputPerMin == 0 and r.outputPerMin == 0:
        continue
      invCsv.add &"{csvEscape(string(isl.id))},{csvEscape(string(resDef.id))}," &
                 &"{csvEscape(resDef.name)},{stored:.2f},{prod:.2f},{cons:.2f}," &
                 &"{deliv:.2f},{r.inputPerMin:.2f},{r.outputPerMin:.2f},{net:.2f}\n"
  writeFile(outDir / "inventories.csv", invCsv)

  # 3. factories.csv
  var facCsv = "island_id,factory_id,building_id,recipe_id,level,status,efficiency,node_id,x,z\n"
  for islId in world.islandOrder:
    if islId notin world.islands: continue
    let isl = world.islands[islId]
    for f in isl.factories:
      let nodeStr = if f.nodeId.isSome: f.nodeId.get else: ""
      facCsv.add &"{csvEscape(string(isl.id))},{csvEscape(string(f.id))}," &
                 &"{csvEscape(string(f.buildingId))},{csvEscape(string(f.recipeId))}," &
                 &"{f.level},{f.status},{f.efficiency:.2f},{csvEscape(nodeStr)}," &
                 &"{f.x:.1f},{f.z:.1f}\n"
  writeFile(outDir / "factories.csv", facCsv)

  # 4. shipments.csv
  var shipCsv = "from_island,to_island,resource_id,qty,remaining_seconds,total_seconds\n"
  for s in world.inTransit:
    shipCsv.add &"{csvEscape(string(s.fromIsland))},{csvEscape(string(s.toIsland))}," &
                &"{csvEscape(string(s.resource))},{s.qty:.2f},{s.remainingSeconds:.1f},{s.totalSeconds:.1f}\n"
  writeFile(outDir / "shipments.csv", shipCsv)
