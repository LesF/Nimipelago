## JSON persistence for savegames and island manifest loading.
##
## Nim vs SQL Server note:
## A savegame is a single versioned JSON file — atomic write via temp file +
## `moveFile` guarantees a crash mid-save won't corrupt the player's save.

import std/[json, jsonutils, os, strutils, tables]
import sim/[catalog, state]
import world/island_data

proc loadIslandDefs*(dir: string): Table[IslandId, IslandDef] =
  result = initTable[IslandId, IslandDef]()
  if not dirExists(dir): return
  for kind, path in walkDir(dir):
    if kind == pcFile and path.endsWith(".json"):
      let def = loadIslandDef(path)
      result[def.id] = def

proc saveWorld*(world: WorldState, path: string) =
  let dir = parentDir(path)
  if dir.len > 0: createDir(dir)
  let tmp = path & ".tmp"
  writeFile(tmp, pretty(world.toJson))
  moveFile(tmp, path)

proc loadWorld*(path: string): WorldState =
  doAssert fileExists(path), "Save file not found: " & path
  result.fromJson(parseFile(path), Joptions(allowMissingKeys: true))
