# Re:Crafted Shaderpack Template and API Reference

Java-structured HLSL (SM 6.6, compiled by DXC at load time) shaderpack template for Re:Crafted. Drop the folder (or a `.zip` of it)
into `%APPDATA%\ReCrafted\shaderpacks\` and pick it in Video Settings > Shader Packs.

Every feature of the built-in LuminaRT pack is built from the public mechanisms described here. The engine contains no special
case for any pack name: bundled packs are discovered, configured, compiled and gated exactly like packs you install yourself.

- [Pack layout](#pack-layout)
- [shaderpack.json](#shaderpackjson) (metadata, `apiVersion`, `capabilities`)
- [Shader stages and entry points](#shader-stages-and-entry-points)
- [Frame constants reference](#frame-constants-reference)
- [Resources: block atlas, material table, ray tracing, rain heightmap](#resources)
- [recrafted_config.json](#recrafted_configjson) (options, reserved ids)
- [materials.json](#materialsjson)
- [Scene encoding](#scene-encoding-a-pack-convention)
- [Debug hooks](#debug-hooks)
- [API versioning and changelog](#api-versioning-and-changelog)

## Pack layout

```
MyPack/                    (or MyPack.zip with the same content at its root)
  shaderpack.json          metadata, apiVersion, capabilities
  pack.png                 icon (optional)
  shaders/
    gbuffers_skybasic.hlsl gbuffers_clouds.hlsl gbuffers_terrain.hlsl gbuffers_water.hlsl gbuffers_entities.hlsl   (all optional)
    prepare*.hlsl deferred*.hlsl raytrace*.hlsl composite*.hlsl final.hlsl                                       (all optional)
    recrafted_config.json  option declarations (UI, defaults, presets)
    shaders.properties     Iris-style profile/screen lists (optional, merged with the JSON)
    materials.json         block texture -> material class rules (optional)
    lib/*.hlsli            your own includes
    lang/en_us.lang        option labels (optional)
```

Anything you do not provide falls back to the engine's own shader for that stage.

## shaderpack.json

```json
{
  "name": "My Pack", "author": "You", "version": "1.0.0", "description": "Shown in the list",
  "apiVersion": 2,
  "capabilities": { "rayTracing": true, "rtTranslucentQuads": false, "upscalerSharpnessScale": 1.0 }
}
```

| Field | Meaning |
| --- | --- |
| `apiVersion` | Shaderpack API revision the pack was written for. Missing = 1. A pack that needs a newer revision than the game supports is refused with a message (it never half-loads). Current: **2**. |
| `capabilities.rayTracing` | `true` builds the terrain acceleration structure (TLAS, within about 64 blocks of the camera) for `RayQuery` in pixel and compute shaders. Unset: inferred from the shader sources (use of `RayQuery`, `TraceHardwareRay`, ...), which is how API 1 packs worked. Declare it explicitly. |
| `capabilities.rtTranslucentQuads` | `true` also puts translucent quads (stained glass, water) into the TLAS. Default `false` (solid and cutout quads only). |
| `capabilities.upscalerSharpnessScale` | Multiplier (0..2) for the game's own upscaler sharpening while the pack is active. Packs with their own sharpen option set this below 1. Default 1. |

## Shader stages and entry points

| File | Entry points | Output |
| --- | --- | --- |
| `gbuffers_skybasic.hlsl` | `SkyVS`, `SkyPS` | sky into the scene target |
| `gbuffers_clouds.hlsl` | `CloudsVS`, `CloudsPS` (may write `SV_Depth`) | clouds, alpha-blended |
| `gbuffers_terrain.hlsl` | `TerrainVS`, `TerrainPS` | opaque and cutout terrain |
| `gbuffers_water.hlsl` | `TerrainVS`, `TerrainTranslucentPS`, `TerrainTranslucentGammaPS` | translucent terrain; the gamma variant writes sRGB-encoded values for the blend view |
| `gbuffers_entities.hlsl` | `EntityVS`, `EntityPS` | entities, weather, world border (also used for inventory models) |
| `prepare*`, `deferred*`, `raytrace*`, `composite`, `composite1..7` | `CompositeVS` + `CompositePS`, or a file with `[numthreads]`: `RaytraceCS` / `ComputeMain` | full-screen stages in `rgba16Float`, run in that order |
| `final.hlsl` | `CompositeVS`, `FinalPS` | writes the swapchain format |

Stage roots, helpers and the `CompositeRoot` layout are in `shaderpack.hlsli` (included from the engine's `Shaders/` folder; also use
`frame.hlsli`, `rootsig.hlsli`, `common.hlsli`). Terrain/water vertex shaders pull packed quads exactly like the engine's `terrain.hlsl`;
copy its vertex stage as your starting point. `RC_ROOTSIG` must be the root signature of every entry point.

`CompositeRoot` (in `g_comp`): `inTex`, `sceneTex` (original scene), `depthTex` (reversed-Z, 0 = sky), `prevTex` (last frame's final
composite output, valid when `flags & 2`), `frameIdx` (CBV index of `FrameConstants`), `passIndex`, `flags` (bit 0 sRGB output, bit 1
`prevTex` valid, bit 2 TLAS ready), `outW/outH/invW/invH`, `time`, `sunElevation`, `rainStrength`, `moonPhase`, `outStorageTex` (UAV for
compute stages), `tlasIdx`, `rtMetaIdx`, `blockTexIdx`, `rtOrigin`.

## Frame constants reference

`ConstantBuffer<FrameConstants> frame = ResourceDescriptorHeap[g_root.frameConstants]` in gbuffers stages (`g_comp.frameIdx` in
composite stages). Declared in `Shaders/frame.hlsli`.

| Field | Meaning |
| --- | --- |
| `viewProj`, `invViewProj`, `prevViewProj` | camera-relative reversed-Z matrices; `prevViewProj` is relative to the previous frame's camera |
| `cameraBlock` (int), `cameraFrac` | camera = floor + frac; world position = block + frac + relative position |
| `planes[6]` | frustum planes |
| `prevCamDelta` | `xyz` = previous camera minus camera, `w` = frame number % 65536 |
| `camForward/Right/Up` | basis vectors; `w`: tan(half FOV Y) / aspect / near plane |
| `screenInfo` | width, height, 1/width, 1/height |
| `fog` | `x/y` fog start/end (blocks), `z` **time in seconds**, `w` clouds mode |
| `settings` | brightness, AO strength, fog enabled, smooth-lighting mode |
| `lightmap` | `x` sky light factor (day/night), `y` block-light flicker (about 1.4), `z` ambient, `w` max draw distance squared |
| `sun`, `moon` | `xyz` direction to the body; `sun.w` = 1 - rain level; `moon.w` = phase (0 full ... 4 new) |
| `sunrise`, `starRow0..2` | sunrise glow colour/strength; world-to-star-frame rows, `starRow0.w` star brightness |
| `skyRGB`, `fogRGB`, `cloudRGBA`, `ambientColor`, `blockTint`, `skyLightColor`, `skyColor` | vanilla sky/lightmap colours from the 26.3 environment attributes |
| `envFog`, `fogColor` | environmental fog range; `fogColor.w > 0.5` = use `fogColor.rgb` (underwater / lava) |
| `nightVision`, `dynLightInfo`, `dynLights[8]` | night vision / darkness, held-light sources (camera-relative position + light level) |
| `lodCover`, `lodCoverBits[128]` | full-detail column mask, so LOD fragments over real chunks can be discarded (`FullDetailCovers` in `common.hlsli`) |
| `distortInv0..2`, `distortRow2` | nausea / portal warp matrices (apply when computing view rays) |
| `frameMeta.x` | **surface wetness 0..1**: rises in rain, dries over about 75 s afterwards (engine-smoothed) |
| `frameMeta.y` | dimension: 0 Overworld, 1 Nether, 2 End |
| `frameMeta.z` | fluid the camera is in: 0 air, 1 water, 2 lava |
| `frameMeta.w` | `asuint()` = bindless index of the [material table](#materialsjson); 0 = the pack ships none |
| `rtOrigin.xyz` | ray-tracing origin offset: TLAS-space position = camera-relative position - `rtOrigin.xyz` |
| `rtOrigin.w` | `asuint()` = `tlasIndex \| (rtMetaIndex << 16)`; `(w & 0xFFFF) == 0` = no TLAS this frame |
| `waterEvents[12]` | recent water disturbances: `x, z` (absolute world), birth time in seconds (compare `fog.z`), strength; all zero = unused. Sources: the player wading, swimming and splashing, plus dropped items, mobs, boats and arrows or thrown projectiles entering, leaving or moving in water within about 56 blocks. The 12 nearest/strongest are sent. |
| `weatherA` | `x` = `asuint()` heap index of the rain-landing heightmap (0 = none), `y/z` = `asint()` window origin block X / Z, `w` = camera lens wetness 0..1 left by water (1 right after the eyes leave water, fades over about 7 s) |
| `weatherB` | `x` camera exposed to rain (0/1), `y` thunder level, `z` rain film on the lens (heavy rain, outdoors), `w` = 1 when the engine hides vanilla rain because the pack draws its own |
| `weatherC` | `xyz` nearest lightning bolt, camera-relative; `w` its flash intensity 0..1 (0 = none) |

Water flow needs no extra data: on a water top face the vertex normal tilts downhill along the current (the corner heights follow the
fluid level), so `normal.xz` is the flow direction and `length(normal.xz)` roughly its speed; vertical water faces are falling or
flowing water.

## Resources

All resources are bindless (`ResourceDescriptorHeap[index]`).

- **Block atlas** (`g_root.blockTextures`; `g_comp.blockTexIdx` in composite stages): `Texture2DArray<float4>`, one layer per block texture, sRGB view (samples are linear), mips present. Cutout cut-off in the engine's own shaders is alpha < 0.5.
- **Material table** (`asuint(frame.frameMeta.w)`): `ByteAddressBuffer`, one `uint` per atlas layer, `Load(layer * 4)`. Layer = `uvw.z` in terrain vertices. Built from your `materials.json`.
- **Ray-tracing scene** (`rtOrigin.w` packing, `capabilities.rayTracing`): `RaytracingAccelerationStructure tlas = ResourceDescriptorHeap[pk & 0xFFFF]`, `StructuredBuffer<uint4> meta = ResourceDescriptorHeap[pk >> 16]` with `pk = asuint(frame.rtOrigin.w)`. Per traced quad (`meta[primitiveIndex >> 1]`): `x` = three 10-bit normal components, `y` = tint RGB (bits 0-23, sRGB) + emission (bits 24-31), `z` = texture layer (bits 0-15) + sky light (bits 16-23), `w` = atlas rectangle (two corners, 4 bits of fraction). Barycentrics map the quad as `(0,0)(1,0)(1,1)(0,1)`; triangle `primitiveIndex & 1` selects the half. Use `RAY_FLAG_FORCE_OPAQUE` and alpha-test yourself with the atlas and the layer.
- **Rain heightmap** (`weatherA.x`, only live while it rains and the pack set `RAIN_STREAKS`): `ByteAddressBuffer` of 64x64 `uint32` columns covering `[origin, origin + 64)` in X/Z, slot = `(x & 63) + (z & 63) * 64` (toroidal, absolute world block ints). `value = ((h + 1024) << 2) | kind` where `h` is the Y of the first free block above the highest block with collision or fluid (where rain lands) and `kind` 0 = none, 1 = rain, 2 = snow. A point `(x, y, z)` is rain-exposed when `kind == 1 && y >= h`. Outside the window, or with index 0, treat the sky as open.

`LuminaRT/shaders/lib/lumina.hlsli` is a complete worked example of all of the above (alpha-tested shadow rays, material lookup, water events, wetness).

## recrafted_config.json

Declares the pack's options. The engine builds the Video Settings screen from it and writes `pack_config.hlsli`, included first by every
stage (`#include "pack_config.hlsli"`).

```json
{ "title": "My Pack", "mainScreen": "main",
  "defaults": { "ENABLE_TINT": true, "EXPOSURE": 1.0 },
  "presets": [ { "id": "default", "label": "Default", "values": { "EXPOSURE": 1.0 } } ],
  "screens": { "main": { "title": "My Pack", "columns": 2, "controls": [
      { "id": "ENABLE_TINT", "type": "toggle", "label": "Warm Tint", "default": true },
      { "id": "EXPOSURE", "type": "slider", "label": "Exposure", "default": 1.0, "min": 0.5, "max": 2.0, "step": 0.05, "format": "%.2f" },
      { "id": "MODE", "type": "choice", "label": "Mode", "default": "a", "choices": [ { "value": "a", "label": "A" } ] },
      { "id": "sub", "type": "submenu", "label": "More...", "submenu": "more" },
      { "id": "btn", "type": "button", "label": "Apply", "action": { "type": "applyPreset", "preset": "default" } } ] } } }
```

Generated defines: toggle `NAME` = 1/0 (plus `NAME_ENABLED` when on); slider `NAME` = number (an integer when `step >= 1`); choice
`NAME_<VALUE>` = 1 and `NAME` = the choice index.

**Reserved option ids** (toggles the engine reads from the generated defines):

| Id | Effect when on |
| --- | --- |
| `RAIN_STREAKS` | the pack draws rain itself: vanilla rain columns and rain splash particles are hidden, the rain heightmap and `weatherB` are supplied |
| `LENS_DROPS` | the engine computes lens wetness (`weatherA.w`, `weatherB.z`); off: both stay 0 and nothing extra is computed |

## materials.json

Optional. Ordered rules classify every block texture (layer name such as `block/oak_leaves`, lower-cased) into a number you define:

```json
{ "format": 1, "default": 0,
  "rules": [
    { "value": 4, "contains": ["obsidian"] },
    { "value": 2, "suffix": ["_leaves"], "exclude": ["azalea"] } ] }
```

The first rule that matches wins. A rule matches when any `contains` substring, `prefix`, `suffix` or `equals` entry matches and no
`exclude` substring does. The engine uploads the result as the material table and knows nothing about the numbers; your shaders give
them meaning (roughness, foliage, emissive, glass, wet-able stone ...). Extra keys such as `name` and `comment` are ignored. Without a
`materials.json` the table index is 0 and every layer is class 0. This template's `lib/helpers.hlsli` shows the lookup
(`TemplateMaterial`); the example `materials.json` here is deliberately tiny.

## Scene encoding (a pack convention)

The scene target is 8-bit sRGB. Packs that want HDR headroom may store `radiance / K` with a marker alpha (LuminaRT uses `K = 4`, alpha 0.5)
in their gbuffers stages and restore `rgb * K` in their first composite or compute stage for pixels carrying the marker; pixels drawn
by the engine (entities, particles, outlines) have alpha 1 and are read as-is. This is entirely inside the pack. A pack that supplies
its own `gbuffers_entities.hlsl` must scale effects that blend onto an encoded scene (weather, world border) the same way. Engine-side,
the only related hook is `capabilities.upscalerSharpnessScale`.

## Debug hooks

Debug builds only (environment variables, ignored in release builds):

`RC_SHOT=<png>` capture one frame and exit (`RC_SHOT_POS/YAW/PITCH/FOV/W/H/RD/SEED/TIME/MIN`, `RC_SHOT_MODE`, `RC_SHOT_DIM=nether|end`,
`RC_SHOT_PLACE="x,y,z,block;..."`, `RC_SHOT_WEATHER=rain|thunder`), `RC_SHOT_BURST=N` write N consecutive frames for flicker diffs,
`RC_SHOT_LIVE=1` keep the simulation running, `RC_SHOT_SWEEP="degPerSec,blocksPerSec"` turn and move the camera,
`RC_SHOT_FREEZE_TIME=<s>` hold `fog.z` still, `RC_SHOT_WETNESS=<0..1>`, `RC_SHOT_RIPPLE="x,z,age,strength;..."`, `RC_SHOT_LENS=<0..1>`,
`RC_SHOT_FLASH="dx,dy,dz,intensity"`, `RC_PERF=1` frame timing, `RECRAFTED_CONFIG=<dir>` separate options/saves/shader cache.

## API versioning and changelog

`apiVersion` is a single integer. New engine fields are only ever appended and old fields keep their meaning within a version; a pack
declaring a version higher than the game's is refused with a clear message.

**API 2**
- `shaderpack.json`: `apiVersion`, `capabilities` (`rayTracing`, `rtTranslucentQuads`, `upscalerSharpnessScale`).
- `materials.json` material table (`frameMeta.w`).
- Pixel-shader ray tracing: TLAS and quad metadata indices in `rtOrigin.w`; translucent quads on request.
- `frameMeta.x` surface wetness, `waterEvents[12]`, `weatherA/B/C`, rain heightmap, reserved options `RAIN_STREAKS` and `LENS_DROPS`.
- Debug hooks listed above.

**API 1** (implicit): composite/final stages, gbuffers replacement stages, `FrameConstants` up to `rtOrigin` (with `rtOrigin.w` as a 0/1
flag), `recrafted_config.json`, `shaders.properties`, compute stages and `TraceHardwareRay` helpers in `shaderpack.hlsli`.
