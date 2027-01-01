## Raylib 3D terrain rendering extracted from `miniworld.nim`.
##
## Keeps all GPU/shader code isolated here so `world/terrain.nim` and
## `sim/*` remain pure headless Nim modules.

import std/math
import raylib
import world/terrain

const TerrainVertexShader* = """
#version 330

in vec3 vertexPosition;
in vec2 vertexTexCoord;
in vec3 vertexNormal;
in vec4 vertexColor;

uniform mat4 mvp;
uniform mat4 matModel;
uniform mat4 matNormal;

out vec3 fragPosition;
out vec2 fragTexCoord;
out vec4 fragColor;
out vec3 fragNormal;

void main()
{
    fragPosition = vec3(matModel * vec4(vertexPosition, 1.0));
    fragTexCoord = vertexTexCoord;
    fragColor = vertexColor;
    fragNormal = normalize(vec3(matNormal * vec4(vertexNormal, 0.0)));

    gl_Position = mvp * vec4(vertexPosition, 1.0);
}
"""

const TerrainFragmentShader* = """
#version 330

in vec3 fragPosition;
in vec2 fragTexCoord;
in vec4 fragColor;
in vec3 fragNormal;

out vec4 finalColor;

uniform vec4 colDiffuse;
uniform vec3 lightDir;
uniform vec4 lightColor;
uniform vec4 ambientLight;
uniform vec3 viewPos;
uniform float seaLevel;
uniform float maxHeight;
uniform float rockSlope;
uniform vec3 fogColor;
uniform float fogDensity;

void main()
{
    vec3 normal = normalize(fragNormal + vec3(0.0, 0.0001, 0.0));
    vec2 p = fragPosition.xz;
    float dist = length(viewPos - fragPosition);

    // Lightweight deterministic variation (replaces 10-layer per-pixel fBM).
    float macroN = 0.5 + 0.5 * sin(p.x * 0.017) * cos(p.y * 0.019);
    float midN   = 0.5 + 0.5 * sin(p.x * 0.11 + p.y * 0.07);

    float h = (fragPosition.y - seaLevel) / maxHeight;
    float slope = 1.0 - normal.y;
    float j = (midN - 0.5) * 0.05;
    float hh = h + j;

    vec3 sand = mix(vec3(0.74, 0.68, 0.49), vec3(0.86, 0.80, 0.62), midN);

    vec3 grass = mix(vec3(0.17, 0.34, 0.10), vec3(0.36, 0.50, 0.16), macroN);
    grass = mix(grass, vec3(0.45, 0.48, 0.22), smoothstep(0.25, 0.5, hh) * 0.6);
    grass *= 0.90 + 0.20 * midN;

    float strata = sin(fragPosition.y * 0.9 + midN * 3.0) * 0.5 + 0.5;
    vec3 rock = mix(vec3(0.33, 0.31, 0.29), vec3(0.52, 0.50, 0.47), strata * 0.6 + macroN * 0.4);

    vec3 snow = vec3(0.93, 0.95, 1.0);

    vec3 seabed = vec3(0.30, 0.34, 0.27) * (0.85 + 0.3 * midN);

    float sandW  = 1.0 - smoothstep(0.015, 0.045, hh);
    float rockW  = max(smoothstep(rockSlope - 0.09, rockSlope + 0.09, slope + j), smoothstep(0.5, 0.65, hh));
    float snowW  = smoothstep(0.76, 0.86, hh) * (1.0 - smoothstep(0.35, 0.6, slope));

    vec3 col = mix(grass, sand, sandW);
    col = mix(col, rock, rockW);
    col = mix(col, snow, snowW);
    if (hh < 0.0) col = mix(sand * 0.75, seabed, smoothstep(0.0, 0.12, -hh));

    vec3 L = normalize(lightDir);
    float diff = max(dot(normal, L), 0.0);
    vec3 toView = viewPos - fragPosition;
    vec3 viewDir = normalize(toView + vec3(0.0, 0.0001, 0.0));
    vec3 halfVec = L + viewDir;
    float hLen = length(halfVec);
    vec3 H = (hLen > 0.0001) ? (halfVec / hLen) : L;
    float spec = pow(max(dot(normal, H), 0.0001), 24.0) * (0.05 + 0.3 * snowW);
    vec3 lit = col * (ambientLight.rgb + diff * lightColor.rgb) + spec * lightColor.rgb;

    float fog = clamp(1.0 - exp(-dist * fogDensity), 0.0, 1.0);
    finalColor = vec4(mix(lit, fogColor, fog) * colDiffuse.rgb, 1.0);
}
"""

type
  TerrainRenderer* = object
    mesh*: Mesh ## Kept alive here; loadModelFromMesh does not take ownership!
    model*: ModelFromMesh
    shader*: Shader
    locViewPos: ShaderLocation
    locSeaLevel: ShaderLocation
    locMaxHeight: ShaderLocation
    locRockSlope: ShaderLocation
    locFogDensity: ShaderLocation
    worldSize*: float32
    seaLevel*: float32

proc vNorm(v: Vector3): Vector3 =
  let len = sqrt(v.x * v.x + v.y * v.y + v.z * v.z)
  if len > 0.00001f:
    Vector3(x: v.x / len, y: v.y / len, z: v.z / len)
  else:
    Vector3(x: 0, y: 1, z: 0)

proc terrainBuffers(t: Terrain): (seq[Vector3], seq[Vector3]) =
  let n = t.n
  let cell = t.cellSize
  let half = t.def.worldSize * 0.5f
  var pos = newSeq[Vector3](n * n)
  var nrm = newSeq[Vector3](n * n)
  template H(x, z: int): float32 = t.heights[clamp(z, 0, n - 1) * n + clamp(x,
      0, n - 1)]
  for z in 0..<n:
    for x in 0..<n:
      pos[x + z * n] = Vector3(x: x.float32 * cell - half, y: H(x, z),
          z: z.float32 * cell - half)
      nrm[x + z * n] = vNorm(Vector3(x: H(x - 1, z) - H(x + 1, z), y: 2 * cell,
          z: H(x, z - 1) - H(x, z + 1)))
  (pos, nrm)

proc asBytes[T](s: seq[T]): seq[byte] =
  result = newSeq[byte](s.len * sizeof(T))
  if s.len > 0: copyMem(result[0].addr, s[0].unsafeAddr, result.len)

proc uploadTerrain(mesh: var Mesh, t: Terrain) =
  let (pos, nrm) = terrainBuffers(t)
  updateMeshBuffer(mesh, 0, asBytes(pos), 0)
  updateMeshBuffer(mesh, 2, asBytes(nrm), 0)

proc applyMapUniforms*(tr: TerrainRenderer, def: MapDef) =
  setShaderValue(tr.shader, tr.locSeaLevel, def.seaLevel)
  setShaderValue(tr.shader, tr.locMaxHeight, def.maxHeight)
  setShaderValue(tr.shader, tr.locRockSlope, def.rockSlope)

proc initTerrainRenderer*(t: Terrain): TerrainRenderer =
  var mesh = genMeshPlane(t.def.worldSize, t.def.worldSize,
                          int32(t.n - 1), int32(t.n - 1))
  uploadTerrain(mesh, t)
  var model = loadModelFromMesh(mesh)

  var shader = loadShaderFromMemory(TerrainVertexShader, TerrainFragmentShader)
  let locLightDir = getShaderLocation(shader, "lightDir")
  let locLightColor = getShaderLocation(shader, "lightColor")
  let locAmbient = getShaderLocation(shader, "ambientLight")
  let locFogColor = getShaderLocation(shader, "fogColor")
  let locViewPos = getShaderLocation(shader, "viewPos")
  let locSeaLevel = getShaderLocation(shader, "seaLevel")
  let locMaxHeight = getShaderLocation(shader, "maxHeight")
  let locRockSlope = getShaderLocation(shader, "rockSlope")
  let locFogDensity = getShaderLocation(shader, "fogDensity")

  setShaderValue(shader, locFogColor, Vector3(x: 158/255, y: 199/255, z: 235/255))
  setShaderValue(shader, locFogDensity, 0.0012f)
  setShaderValue(shader, locLightDir, Vector3(x: 0.5, y: 1.0, z: 0.3))
  setShaderValue(shader, locLightColor, Vector4(x: 1.0, y: 0.95, z: 0.8, w: 1.0))
  setShaderValue(shader, locAmbient, Vector4(x: 0.25, y: 0.25, z: 0.35, w: 1.0))

  Model(model).materials[0].shader = shader
  result = TerrainRenderer(
    mesh: move mesh,
    model: move model,
    shader: move shader,
    locViewPos: locViewPos,
    locSeaLevel: locSeaLevel,
    locMaxHeight: locMaxHeight,
    locRockSlope: locRockSlope,
    locFogDensity: locFogDensity,
    worldSize: t.def.worldSize,
    seaLevel: t.def.seaLevel
  )
  result.applyMapUniforms(t.def)

proc updateTerrain*(tr: var TerrainRenderer, t: Terrain) =
  uploadTerrain(tr.mesh, t)
  tr.worldSize = t.def.worldSize
  tr.seaLevel = t.def.seaLevel
  tr.applyMapUniforms(t.def)

proc setFogDensity*(tr: TerrainRenderer, density: float32) =
  if tr.locFogDensity.int32 >= 0:
    setShaderValue(tr.shader, tr.locFogDensity, density)

proc setViewPos*(tr: TerrainRenderer, pos: Vector3) =
  if tr.locViewPos.int32 >= 0:
    setShaderValue(tr.shader, tr.locViewPos, pos)

proc drawTerrain*(tr: TerrainRenderer) =
  drawModel(Model(tr.model), Vector3(x: 0, y: 0, z: 0), 1.0f, White)

proc drawSea*(tr: TerrainRenderer) =
  drawPlane(Vector3(x: 0, y: tr.seaLevel, z: 0),
            Vector2(x: tr.worldSize * 4, y: tr.worldSize * 4),
            Color(r: 30, g: 95, b: 145, a: 170))

proc drawTerrainAndSea*(tr: TerrainRenderer) =
  tr.drawTerrain()
  tr.drawSea()

proc unloadTerrain*(tr: var TerrainRenderer) =
  ## Must be called before `closeWindow()` so OpenGL destructors run with a valid context.
  ## Clear the copied shader reference on the model before resetting to prevent a double-free.
  if Model(tr.model).materialCount > 0:
    zeroMem(addr Model(tr.model).materials[0].shader, sizeof(Shader))
  reset(tr.model)
  reset(tr.mesh)
  reset(tr.shader)
