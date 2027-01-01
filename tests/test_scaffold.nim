import std/[options, os, tables, unittest]
import world/[terrain, island_data]
import sim/[catalog, state]
import data/[persistence, export_report]

suite "Nimipelago headless scaffold":
  test "catalog, islands, simulation, persistence, and CSV export":
    let cat = loadCatalog("data/catalog.json")
    check cat.hasResource(ResourceId("timber"))
    check cat.hasRecipe(RecipeId("saw_planks"))
    check cat.hasBuilding(BuildingId("dock"))

    let islandDefs = loadIslandDefs("data/islands")
    check IslandId("island_01") in islandDefs
    check IslandId("island_02") in islandDefs

    # Separate MapDef + seedOverride works cleanly
    var isl1Def = islandDefs[IslandId("island_01")]
    let isl2Def = islandDefs[IslandId("island_02")]
    let map1 = isl1Def.resolveMapDef(".")
    let map2 = isl2Def.resolveMapDef(".")
    check map1.seed == 1336'u32
    check map2.seed == 2048'u32

    # Generate terrain for island 1 and populate procedural resource nodes
    let t1 = generate(map1)
    isl1Def.resourceNodes = isl1Def.findProceduralNodes(t1)
    check isl1Def.resourceNodes.len == 5
    check isl1Def.validateNodes(t1).len == 0

    # Initialize world
    var world = initWorld([isl1Def, isl2Def])
    check world.islands[IslandId("island_01")].unlocked
    check not world.islands[IslandId("island_02")].unlocked

    # Starter supplies to build extractors & workshops
    world.islands[IslandId("island_01")].inventory.addStock(ResourceId("timber"), 25.0f, trackProduced = false)
    world.islands[IslandId("island_01")].inventory.addStock(ResourceId("iron_ore"), 15.0f, trackProduced = false)

    let timberNode = isl1Def.resourceNodes[0]
    let ironNode = isl1Def.resourceNodes[^1]
    check world.islands[IslandId("island_01")].placeFactory(
      cat, isl1Def, BuildingId("extractor"), RecipeId("log_timber"),
      timberNode.x, timberNode.z, some(timberNode.id))
    check world.islands[IslandId("island_01")].placeFactory(
      cat, isl1Def, BuildingId("extractor"), RecipeId("mine_iron"),
      ironNode.x, ironNode.z, some(ironNode.id))
    check world.islands[IslandId("island_01")].placeFactory(
      cat, isl1Def, BuildingId("workshop"), RecipeId("saw_planks"), 0, 0)
    check world.islands[IslandId("island_01")].placeFactory(
      cat, isl1Def, BuildingId("workshop"), RecipeId("smelt_iron"), 10, 0)

    # Run 60 seconds of economy (1s steps)
    var defsTable = initTable[IslandId, IslandDef]()
    defsTable[isl1Def.id] = isl1Def
    defsTable[isl2Def.id] = isl2Def
    for _ in 0..<60:
      world.tick(cat, defsTable, 1.0f)

    check world.islands[IslandId("island_01")].inventory.stockOf(ResourceId("planks")) > 20.0f
    check world.islands[IslandId("island_01")].inventory.stockOf(ResourceId("iron_plate")) > 12.0f

    # Build dock & ship, then ship required resources to island_02
    check world.islands[IslandId("island_01")].buildDock(cat, BuildingId("dock"))
    check world.islands[IslandId("island_01")].buildShip(cat, BuildingId("shipyard"), RecipeId("build_sloop"))
    check world.dispatchShipment(isl1Def, ResourceId("planks"), 10.0f)
    check world.dispatchShipment(isl1Def, ResourceId("iron_plate"), 6.0f)
    check world.inTransit.len == 2

    # Export CSVs while shipments are in transit so shipments.csv has rows
    let tmpExport = getTempDir() / "nimipelago_test_export"
    exportWorldCsv(world, cat, defsTable, tmpExport)
    check fileExists(tmpExport / "summary.csv")
    check fileExists(tmpExport / "inventories.csv")
    check fileExists(tmpExport / "factories.csv")
    check fileExists(tmpExport / "shipments.csv")

    # Save & reload JSON round-trip
    let tmpSave = getTempDir() / "nimipelago_test_save.json"
    saveWorld(world, tmpSave)
    var loaded = loadWorld(tmpSave)
    check loaded.inTransit.len == 2
    check loaded.islands[IslandId("island_01")].factories.len == 4

    # Advance past transit time -> shipments arrive, island_01 completes, island_02 unlocks
    loaded.tick(cat, defsTable, 20.0f)
    check loaded.inTransit.len == 0
    check loaded.islands[IslandId("island_01")].completed
    check loaded.islands[IslandId("island_02")].unlocked
    check loaded.islands[IslandId("island_02")].inventory.stockOf(ResourceId("planks")) == 10.0f
    check loaded.islands[IslandId("island_02")].inventory.stockOf(ResourceId("iron_plate")) == 6.0f

    removeFile(tmpSave)
    removeDir(tmpExport)

  test "vehicle catalog, driveable selection, and proximity switching":
    let cat = loadCatalog("data/catalog.json")
    check cat.hasVehicle(VehicleTypeId("truck"))
    check cat.hasVehicle(VehicleTypeId("truck_flat"))
    check cat.hasVehicle(VehicleTypeId("delivery"))
    check cat.hasVehicle(VehicleTypeId("delivery_flat"))
    check cat.hasVehicle(VehicleTypeId("tractor"))
    check cat.hasVehicle(VehicleTypeId("tractor_shovel"))
    check cat.getVehicle(VehicleTypeId("truck")).driveable
    check not cat.getVehicle(VehicleTypeId("tractor")).driveable

    let islandDefs = loadIslandDefs("data/islands")
    let isl1Def = islandDefs[IslandId("island_01")]
    var world = initWorld([isl1Def])
    let isl = addr world.islands[isl1Def.id]

    discard isl[].spawnVehicle(cat, VehicleTypeId("truck"), 0.0f, 0.0f)
    discard isl[].spawnVehicle(cat, VehicleTypeId("tractor"), 5.0f, 0.0f)
    discard isl[].spawnVehicle(cat, VehicleTypeId("delivery"), 12.0f, 0.0f)
    discard isl[].spawnVehicle(cat, VehicleTypeId("delivery_flat"), 200.0f, 0.0f)

    # First driveable vehicle is auto-selected
    check isl[].activeVehicleIndex == 0

    # Proximity switch finds `delivery` (12 units away), ignores non-drivable `tractor` (5 units) and far `delivery_flat` (200 units)
    check isl[].nearestOtherDriveable(20.0f) == 2
    check isl[].nearestOtherDriveable(8.0f) == -1

    # Map-view cycling skips non-drivable `tractor` and reaches `delivery_flat` regardless of distance
    check isl[].cycleDriveableVehicle().get == VehicleId("island_01_v3")
    check isl[].cycleDriveableVehicle().get == VehicleId("island_01_v4")
    check isl[].cycleDriveableVehicle().get == VehicleId("island_01_v1")

