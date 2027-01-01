## Lightweight raylib overlay showing the active island's inventory,
## factories, active rates/min, dock/ship status, and level goal progress.

import std/[strformat, tables]
import raylib
import sim/[catalog, state]
import world/island_data

proc drawOverviewPanel*(world: WorldState, cat: Catalog,
                        islandDefs: Table[IslandId, IslandDef],
                        panelX, panelY, panelW, panelH: int32) =
  if world.activeIslandId notin world.islands: return
  let isl = world.islands[world.activeIslandId]
  let def = islandDefs[world.activeIslandId]
  let rates = isl.ratesPerMin(cat)

  drawRectangle(panelX, panelY, panelW, panelH, Color(r: 18, g: 24, b: 32, a: 220))
  drawRectangleLines(panelX, panelY, panelW, panelH, Color(r: 120, g: 165, b: 200, a: 255))

  var y = panelY + 14
  let x = panelX + 16
  let statusTag =
    if isl.completed: "COMPLETED"
    elif isl.unlocked: "ACTIVE"
    else: "LOCKED"
  drawText(&"{def.name}  [Tier {def.tier}]  -  {statusTag}", x, y, 20, Skyblue)
  y += 28

  let dockText = if isl.hasDock: "Built" else: "Missing"
  drawText(&"Dock: {dockText}   |   Ships Built: {isl.shipsBuilt}   |   In Transit: {world.inTransit.len}",
           x, y, 16, Raywhite)
  y += 24

  # --- Inventory table
  drawText("Inventory (Stored | Delivered | Out/min)", x, y, 16, Gold)
  y += 20
  for rDef in cat.data.resources:
    let stored = isl.inventory.stockOf(rDef.id)
    let deliv = isl.delivered.getOrDefault(rDef.id, 0.0f)
    let rate = rates.getOrDefault(rDef.id, ResourceRate(resource: rDef.id))
    let net = rate.outputPerMin - rate.inputPerMin
    let color = if net > 0.01f: Green elif net < -0.01f: Orange else: Lightgray
    drawText(&"{rDef.name:<14}  {stored:6.1f}  |  {deliv:5.1f}  |  {rate.outputPerMin:5.1f}/m (net {net:+.1f})",
             x, y, 14, color)
    y += 18

  y += 10
  # --- Factories list
  drawText(&"Factories ({isl.factories.len})", x, y, 16, Gold)
  y += 20
  if isl.factories.len == 0:
    drawText("(none placed yet)", x, y, 14, Gray)
    y += 18
  else:
    for f in isl.factories:
      let sColor =
        case f.status
        of fsRunning: Green
        of fsStarved: Red
        of fsIdle: Gray
      drawText(&"{f.id}  {f.recipeId}  Lv{f.level}  [{f.status}]  eff {f.efficiency:.1f}x",
               x, y, 14, sColor)
      y += 18
      if y > panelY + panelH - 80:
        drawText("...", x, y, 14, Gray)
        y += 18
        break

  y += 10
  # --- Goal summary
  drawText("Level Goal:", x, y, 16, Gold)
  y += 20
  if def.goal.requireDock:
    drawText(&"- Dock built: {isl.hasDock}", x, y, 14, if isl.hasDock: Green else: Raywhite)
    y += 17
  if def.goal.requireShip:
    drawText(&"- Ship built: {isl.shipsBuilt > 0}", x, y, 14, if isl.shipsBuilt > 0: Green else: Raywhite)
    y += 17
  for g in def.goal.deliveries:
    let have = isl.delivered.getOrDefault(g.resource, 0.0f)
    drawText(&"- Ship {g.resource}: {have:.1f} / {g.qty:.1f}", x, y, 14,
             if have >= g.qty: Green else: Raywhite)
    y += 17
