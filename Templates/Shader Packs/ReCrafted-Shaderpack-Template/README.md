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
- [Denoiser guides (DLSS Ray Reconstruction)](#denoiser-guides-dlss-ray-reconstruction)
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
| `apiVersion` | Shaderpack API revision the pack was written for. Missing = 1. A pack that needs a newer revision than the game supports is refused with a message (it never half-loads). Current: **3**. |
| `capabilities.rayTracing` | `true` builds the terrain acceleration structure (TLAS, within about 64 blocks of the camera) for `RayQuery` in pixel and compute shaders. Unset: inferred from the shader sources (use of `RayQuery`, `TraceHardwareRay`, ...), which is how API 1 packs worked. Declare it explicitly. |
| `capabilities.rtTranslucentQuads` | `true` also puts translucent quads (stained glass, water) into the TLAS. Default `false` (solid and cutout quads only). |
| `capabilities.upscalerSharpnessScale` | Multiplier (0..2) for the game's own upscaler sharpening while the pack is active. Packs with their own sharpen option set this below 1. Default 1. |
| `capabilities.denoiser` | `"dlss_rr"`: the pack can feed NVIDIA DLSS Ray Reconstruction, see [Denoiser guides](#denoiser-guides-dlss-ray-reconstruction). Default: none (the pack denoises itself). |
| `capabilities.denoiserAfterStage` | Stem of the stage after which the denoiser runs (`"raytrace"`, `"composite"`, `"deferred1"` ...). Default: before the first stage. |
| `capabilities.rtEntities` | `true` adds entities (mobs, players in third person, boats, dropped items, chests and other block entities within 56 blocks) to the ray-tracing scene as opaque proxy quads, see [Entities in the ray scene](#entities-in-the-ray-scene). Default `false`. |
| `capabilities.meshExpansion` | Array of `{ "layer": "opaque" or "cutout", "faces": ["up", ...] or "all", "instances": 2..15 }`: the engine draws those terrain buckets `instances` times, see [Mesh expansion](#mesh-expansion). Default: none (every quad is drawn once). |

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
| `blockEdits[8]` | the 8 most recent block changes and crack stages: `xyz` = absolute world position of the block centre, `w` = time in seconds (compare `fog.z`) of the change, **negative for a crack stage** (the block itself repaints, the light around it does not change); all zero = unused. Use it to drop temporal history exactly where the picture changed (see `composite1.hlsl` of the example pack). Explosions and fills share one event per cluster. |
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
- **Ray-tracing scene** (`rtOrigin.w` packing, `capabilities.rayTracing`): `RaytracingAccelerationStructure tlas = ResourceDescriptorHeap[pk & 0xFFFF]`, `StructuredBuffer<uint4> meta = ResourceDescriptorHeap[pk >> 16]` with `pk = asuint(frame.rtOrigin.w)`. Per traced quad (`meta[(primitiveIndex >> 1) + InstanceID]`, `InstanceID` is 0 for terrain, see [Entities in the ray scene](#entities-in-the-ray-scene)): `x` = three 10-bit normal components, `y` = tint RGB (bits 0-23, sRGB) + emission (bits 24-31), `z` = texture layer (bits 0-15) + sky light (bits 16-23), `w` = atlas rectangle (two corners, 4 bits of fraction). Barycentrics map the quad as `(0,0)(1,0)(1,1)(0,1)`; triangle `primitiveIndex & 1` selects the half. Use `RAY_FLAG_FORCE_OPAQUE` and alpha-test yourself with the atlas and the layer.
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

The engine only ever reads these defines (any pack may define them); everything else a pack exposes in `recrafted_config.json` is private to that pack.
The reserved ids above are the whole contract: a pack that does not define them gets the vanilla rain and no lens computation.
LuminaRT's own options (`DUST_DENSITY`, `DUST_SIZE`, `WATER_CLARITY`, `WATER_DEPTH_TINT`, `WATER_FLOW`, `RAIN_QUALITY`, `NETHER_ATMOSPHERE`,
`NETHER_EMBERS`) are examples of pack-side sliders and toggles that need no engine support.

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

## Denoiser guides (DLSS Ray Reconstruction)

Stochastic lighting (ray-traced shadows, GI, reflections) needs a denoiser. A pack can write its own (LuminaRT's `composite1` accumulates
over time), or it can declare that it feeds **NVIDIA DLSS Ray Reconstruction (RR)**, which denoises *and* upscales in one pass and is
usually far better than a hand-written filter. RR is optional and the engine never assumes it: the same pack source must keep working
with its own denoiser.

```json
"capabilities": { "denoiser": "dlss_rr", "denoiserAfterStage": "raytrace" }
```

**When it is on.** The user sees *Video Settings > Upscaling > DLSS Ray Reconstruction* only if the active pack declares
`denoiser: "dlss_rr"` **and** the machine can run it (RTX GPU, recent driver, `nvngx_dlssd.dll` available, a build with the NGX SDK).
It needs the DLSS upscaler and uses its Quality Preset for the internal resolution (RR has fixed ratios: 33 / 50 / 58 / 67 % and DLAA). The
setting is stored as `dlssRayReconstruction` in `options.json`. Whenever the toggle is off, unsupported, or a runtime error occurs, the
engine recompiles the pack with `RC_DLSS_RR 0` and everything runs exactly as without RR.

**What the engine does while it is on** (nothing here is pack code):
- compiles every pack stage with `#define RC_DLSS_RR 1` (always defined, 0 or 1, from `pack_config.hlsli`, so packs can `#if` it),
- jitters the projection with a 64-phase Halton sequence (`viewProj` in `FrameConstants` already contains the jitter, like any other camera matrix),
- adds four **guide render targets** to the opaque terrain pass (below), builds a camera motion-vector buffer from depth and the previous
  matrices, and runs RR on the HDR colour at the end of the stage named by `denoiserAfterStage` (without it: before the first stage, on
  the gbuffers scene target),
- runs every later stage and `final.hlsl` **at output resolution** (`CompositeRoot.outW/outH` and `invW/invH` are the output size), with their own
  history: `prevTex` is last frame's output-resolution result (`flags & 2`). Stages *before* the denoiser run at render resolution and get no
  history (`flags & 2` clear). The depth texture stays at render resolution; `SampleDepth(uv)` and a `Load` at a UV-derived pixel work at any size.

**What the pack must do.** Include `shaderpack_guides.hlsli` in `gbuffers_terrain.hlsl` and write the guides next to the colour:

```hlsl
#include "shaderpack_guides.hlsli"
struct TerrainOut { float4 color : SV_Target0; RC_GUIDE_TARGETS };   // RC_GUIDE_TARGETS is empty when RC_DLSS_RR is 0
TerrainOut TerrainPS(VSOut i) {
    RCGuides g = RCDefaultGuides(normalize(i.normal));              // 0.5 albedo, no specular, rough, "sky" hit distance
    ...                                                              // shade as usual; fill what the lighting is multiplied with:
    g.diffuseAlbedo  = albedo * (1 - metal);                        // linear 0..1
    g.specularAlbedo = RCEnvBRDFApprox(f0, roughness, saturate(dot(N, V)));   // 0 for surfaces without specular lighting
    g.normal = N; g.roughness = roughness;                          // world-space shading normal, linear roughness
    g.hitDistance = rayHit ? hitT : RC_GUIDE_SKY_DISTANCE;          // blocks, for specular rays you trace yourself
    TerrainOut o; o.color = ...; RC_WRITE_GUIDES(o, g); return o;   // expands to nothing when RC_DLSS_RR is 0
}
```

| Target | Format | Content |
| --- | --- | --- |
| `SV_Target0` | the scene target | colour as today (the noisy lit colour; keep your own encoding, e.g. radiance / K) |
| `SV_Target1` | `rgba8` | diffuse albedo, linear (alpha unused): what your diffuse lighting is multiplied with |
| `SV_Target2` | `rgba8` | specular albedo, linear: `RCEnvBRDFApprox(f0, roughness, N.V)`; zero for surfaces your shader gives no specular |
| `SV_Target3` | `rgba16f` | world-space unit shading normal (xyz) and linear roughness 0..1 (w) |
| `SV_Target4` | `r32f` | specular hit distance in blocks (`RC_GUIDE_SKY_DISTANCE` = 65504 for "no hit / sky") |

Pixels with no terrain (sky) are cleared by the engine to RR's recommended defaults (diffuse 0.5, specular 0, normal 0, roughness 0, distance
65504). Notes: the guides only cover the opaque terrain pass; entities, clouds and translucent surfaces drawn afterwards keep the guides of
whatever opaque pixel is behind them, so RR treats them as part of that surface. Depth written by clouds and entities is used for the motion
vectors, which are camera motion only (reprojected from depth). Make the noise in your colour decorrelated per pixel and per frame (the
example pack uses interleaved gradient noise offset per frame), turn your own temporal accumulation off under `RC_DLSS_RR` (the example's
`composite1.hlsl` passes the colour through) and do not pre-blur: RR expects *noisy, un-denoised* HDR in linear space before tone mapping, so
bloom, grading and tone mapping belong in stages after `denoiserAfterStage`.

**Distribution.** The Re:Crafted source repositories and shader packs contain no NVIDIA binaries. The engine's `Scripts/fetch-dlss.ps1` copies the
production `nvngx_dlssd.dll` (and the NGX headers / import library needed to build) from a local NVIDIA Streamline SDK into the git-ignored `.cache/`
(the copy of the DLL in the SDK's `development` folder draws a "DO NOT DISTRIBUTE" watermark and must not be shipped). Builds without them report RR as
unavailable and packs keep their own denoiser. Shipping the production DLL in an application release is allowed under NVIDIA's RTX SDKs license, which
requires the license files to travel with it, a notification to NVIDIA before commercial release, and NVIDIA attribution in the credits; details are in the
engine README ("NVIDIA DLSS and Ray Reconstruction"). A shader pack itself never contains or loads NVIDIA code.

## Mesh expansion

Terrain quads are 1x1 block faces, so a pack cannot grow geometry past the cube on its own. `capabilities.meshExpansion` fixes that
without any engine special case: for each listed bucket the GPU culling stage sets the draw's instance count to `instances`, so every
quad of that bucket reaches **your vertex shader** `instances` times, with `SV_InstanceID` = 0 for the quad itself and 1 ... N-1 for
extra copies.

```json
"capabilities": { "meshExpansion": [
  { "layer": "opaque", "faces": ["up"], "instances": 10 },
  { "layer": "cutout", "faces": "all",  "instances": 4 }
] }
```

- `layer`: `opaque` (solid blocks) or `cutout` (leaves, plants, glass panes ...). `faces`: any of `down up north south west east`, or `"all"`.
- Declare `uint inst : SV_InstanceID` on `TerrainVS`. Instance 0 must produce the plain quad. For instances above 0 decide from the quad whether it
  applies (your [material class](#materialsjson) via `LMaterial(frame, texture)`, face, distance) and either emit a card or **collapse the quad**
  (`SV_Position = float4(2, 2, 2, 1)` for all four vertices: it is clipped away for free). Different materials of one bucket can therefore
  grow different things: the example pack grows 9 tapered grass blades above every grass-top quad (0.4-0.9 of a block, swaying, thinned and
  shortened with distance) and 3 leaf cards per exposed leaf face that spill 0.1-0.5 block out of the cube.
- The extra geometry is not part of the ray-tracing acceleration structure and not an entity: it is drawn in the same pass with the same
  pixel shader, so give it a flag (the example uses `flags` bits 5 and 6 plus a seed in the upper bits) and light it however you like. Cards are
  usually double-sided: pick the winding in the vertex shader (swap `c.x` to `1 - c.x` when the card faces away from the camera; the front
  face is the one whose right-handed `u x v` normal points at the viewer).
- Cost: every instance runs the vertex shader for every quad of the bucket (collapsed ones cost almost nothing). Keep `instances` small,
  collapse early and thin cards out with distance. Back-face and frustum culling stay per section; extra geometry may stick out of a
  section by up to about one block.
- Packs that do not declare it get one instance per quad exactly as before.
- The example pack also hides the vanilla sprite quads it replaces without any block name in the engine: `materials.json` gives `short_grass` / `fern`
  and `tall_grass` / `large_fern` their own classes (`tuft` = 15, `tallGrass` = 16), and its vertex shader collapses instance 0 of those classes
  while the grown blades stand in. Classes are just numbers of your own choosing; the engine never interprets them. Both effects can be switched
  off in the pack's own options (`GRASS_BLADES`, `LEAF_SPILL` in `recrafted_config.json`), which also restores the plain sprites.
- Shadows on grown geometry: the ray-tracing scene does not contain it, so the example traces one sun ray per card in the **vertex shader**
  (from the card's centre) and hands the visibility to the pixel shader in an interpolant; blades therefore sit in the same shadows as the ground.

## Entities in the ray scene

`"capabilities": { "rtEntities": true }` makes the engine put the entities it draws into the TLAS every frame, so shadow, occlusion and
reflection rays see them. Nothing is entity-specific in the engine's shading: this is geometry plus metadata, and the pack decides what to do with it.

- **Geometry.** The opaque quads of this frame's entity batch (the same posed quads the entity pass draws: mobs, remote players, the local player
  in third person only, boats, dropped items, block entities) within 56 blocks of the camera, at most 8192 quads. The first-person hand is not
  part of it. Translucent quads (ice, slime outer layer, stained glass) are left out. Entities are opaque in the ray scene: no per-texel alpha test.
- **TLAS layout.** Instance 0 is the terrain (`InstanceMask` 0xFF, `InstanceID` 0). Instance 1 is the entity proxy BLAS (`InstanceMask` 0x02,
  `InstanceID` 131072). Rays with the default mask 0xFF hit both; pass a mask of `0x01` to ignore entities. The TLAS is rebuilt every frame
  (the entity BLAS only when the capability is on; cost is well below a millisecond for fifty entities).
- **Metadata.** A hit's record is `meta[(PrimitiveIndex() >> 1) + InstanceID()]`; for terrain `InstanceID()` is 0 so existing code keeps working
  once you add the offset (packs that never enable `rtEntities` can ignore this). Entity records use the terrain layout with `z & 0xFFFF == 0xFFFF`
  as the marker: opaque, untextured, `x` = the quad's geometric normal, `y` = its lit tint (sRGB, the vertex colour the entity pass draws),
  emission 0. Do not sample the atlas or the material table for layer 0xFFFF (`LMaterial` returns the standard class).
- **Shading entities.** The entity shader (`gbuffers_entities.hlsl`) gets two extra root dwords in `EntityRoot`: dword 30 `frameConstants`
  (heap index of `FrameConstants`, 0 for GUI models) and dword 31 `blockTextures` (heap index of the block atlas, 0 if none). With them the pack
  reads the sun and the ray scene itself. The example derives the surface normal from `ddx/ddy` of the camera-relative position, lifts the ray origin
  0.07 block off the surface (no self-shadow acne) and traces one sun ray plus one cosine occlusion ray per pixel; the temporal stage smooths them.
  Shadows are applied by faces turned towards the sun only, so the vanilla diffuse term keeps shading the far side.
- The engine skips vanilla's blob shadow under mobs while the capability is on, because the ray-traced shadow replaces it.

## Scene encoding (a pack convention)

The scene target is 8-bit sRGB. Packs that want HDR headroom may store `radiance / K` with a marker alpha (LuminaRT uses `K = 4`, alpha 0.5)
in their gbuffers stages and restore `rgb * K` in their first composite or compute stage for pixels carrying the marker; pixels drawn
by the engine (entities, particles, outlines) have alpha 1 and are read as-is. This is entirely inside the pack. A pack that supplies
its own `gbuffers_entities.hlsl` must scale effects that blend onto an encoded scene (weather, world border) the same way. Engine-side,
the only related hook is `capabilities.upscalerSharpnessScale`.

## Debug hooks

Debug builds only (environment variables, ignored in release builds):

`RC_SHOT=<png>` capture one frame and exit (`RC_SHOT_POS/YAW/PITCH/FOV/W/H/RD/SEED/TIME/MIN`, `RC_SHOT_MODE`, `RC_SHOT_DIM=nether|end`,
`RC_SHOT_PLACE="x,y,z,block|x1,y1,z1,x2,y2,z2,block|..."` (the 7-field form fills the box between two corners), `RC_SHOT_WEATHER=rain|thunder`), `RC_SHOT_BURST=N` write N consecutive frames for flicker diffs,
`RC_SHOT_MOBS="pig@x,y,z,yaw;zombie@x,y,z"` spawn mobs, `RC_SHOT_PERSPECTIVE=1` third person, `RC_SHOT_DROP=apple*3,stone` dropped items, `RC_SHOT_LIVE=1` keep the simulation running, `RC_SHOT_SWEEP="degPerSec,blocksPerSec"` turn and move the camera,
`RC_SHOT_FREEZE_TIME=<s>` hold `fog.z` still, `RC_SHOT_WETNESS=<0..1>`, `RC_SHOT_RIPPLE="x,z,age,strength;..."`, `RC_SHOT_LENS=<0..1>`,
`RC_SHOT_BREAK_LIVE="x,y,z,startFrame,crackFrames"` (with `RC_SHOT_LIVE=1` and `RC_SHOT_BURST=N`: cracks the block through `crackFrames` stages from burst frame `startFrame`, then breaks it, to test history invalidation), `RC_SHOT_SWEEP="degPerSec,blocksPerSec"` (pins pitch; `0,0` freezes the camera against mouse drift), `RC_SHOT_FLASH="dx,dy,dz,intensity"`, `RC_SHOT_BIOME=<biome id>` (sky and fog colours of that biome everywhere, to compare Nether biome hazes in one scene), `RC_SHOT_FIXED_BIOME=<biome id>` (with `RC_SHOT_PRESET=single_biome_surface`), `RC_SHOT_LENS=<0..1>` forces the camera lens wetness, `RC_PERF=1` frame timing, `RC_SHOT_UPSCALER=2` (shots default to the upscaler off; 2 = DLSS, needed for Ray Reconstruction), `RC_RR_LOG=1` print Ray Reconstruction status, `RC_RR_OFF=1` force the pack's own denoiser, `RC_RR_NOJITTER=1`, `RECRAFTED_CONFIG=<dir>` separate options/saves/shader cache.

## API versioning and changelog

`apiVersion` is a single integer. New engine fields are only ever appended and old fields keep their meaning within a version; a pack
declaring a version higher than the game's is refused with a clear message.

**API 3**
- `shaderpack.json` `capabilities.denoiser` (`"dlss_rr"`) and `capabilities.denoiserAfterStage`: opt in to NVIDIA DLSS Ray Reconstruction.
  Engine-defined `RC_DLSS_RR` (0 / 1, appended to `pack_config.hlsli`), `shaderpack_guides.hlsli` (`RCGuides`, `RC_GUIDE_TARGETS`,
  `RC_WRITE_GUIDES`, `RCEnvBRDFApprox`), four extra terrain render targets, a jittered `viewProj`, output-resolution stages after the denoiser.
- `shaderpack.json` `capabilities.meshExpansion`: instanced extra geometry from terrain quads (see [Mesh expansion](#mesh-expansion)).
- `shaderpack.json` `capabilities.rtEntities`: entity proxy quads in the TLAS, metadata offset by `InstanceID`, `EntityRoot` dwords 30 / 31
  (see [Entities in the ray scene](#entities-in-the-ray-scene)).
- `frameConstants.blockEdits[8]`: recent block changes (xyz = block centre, w = time; negative w = a crack stage) so a temporal stage can drop its history there.

**API 2**
- `shaderpack.json`: `apiVersion`, `capabilities` (`rayTracing`, `rtTranslucentQuads`, `upscalerSharpnessScale`).
- `materials.json` material table (`frameMeta.w`).
- Pixel-shader ray tracing: TLAS and quad metadata indices in `rtOrigin.w`; translucent quads on request.
- `frameMeta.x` surface wetness, `waterEvents[12]`, `weatherA/B/C`, rain heightmap, reserved options `RAIN_STREAKS` and `LENS_DROPS`.
- Debug hooks listed above.

**API 1** (implicit): composite/final stages, gbuffers replacement stages, `FrameConstants` up to `rtOrigin` (with `rtOrigin.w` as a 0/1
flag), `recrafted_config.json`, `shaders.properties`, compute stages and `TraceHardwareRay` helpers in `shaderpack.hlsli`.
