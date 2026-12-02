# Re:Crafted Shaderpack Template

Java-structured HLSL SM 6.6 shaderpack template. Drop into %APPDATA%\ReCrafted\shaderpacks\.

## Engine extension points (used by the LuminaRT example)

Everything below is optional. A pack that ignores it keeps working exactly as before.

### Frame constants

`frame.hlsli` is available in every gbuffers shader. Two fields carry extra data for shaderpacks:

| Field | Contents |
| --- | --- |
| `frame.frameMeta.y` | dimension: 0 Overworld, 1 Nether, 2 End |
| `frame.frameMeta.x` | smoothed surface wetness 0..1: rises in rain, dries over about a minute afterwards |
| `frame.frameMeta.w` | `asuint()` = bindless index of the **material table** (0 = none), see below |
| `frame.rtOrigin.xyz` | ray-tracing origin offset: `ray.Origin = relPos - rtOrigin.xyz` |
| `frame.rtOrigin.w` | `asuint()` = `tlasIndex \| (rtMetaIndex << 16)`; low 16 bits 0 = no TLAS yet |
| `frame.waterEvents[12]` | recent water disturbances: `x, z` (world), birth time in seconds (compare with `frame.fog.z`), strength; zero = unused. Filled while the player wades, swims or splashes |

### Water disturbances

`frame.waterEvents` lets a water shader draw expanding rings where the player moved through water. See `LWaterEvents` in
`LuminaRT/shaders/lib/lumina.hlsli`. Debug builds accept `RC_SHOT_RIPPLE="x,z,age,strength;..."` to place rings for screenshots, and
`RC_SHOT_BURST=N` writes N consecutive frames for flicker diffs.

### Inline ray tracing from pixel shaders

Because the TLAS index travels in the frame constants, `terrain` and `water` pixel shaders can open it directly:

```hlsl
uint pk = asuint(frame.rtOrigin.w);
RaytracingAccelerationStructure tlas = ResourceDescriptorHeap[pk & 0xFFFF];
RayQuery<RAY_FLAG_FORCE_OPAQUE | RAY_FLAG_ACCEPT_FIRST_HIT_AND_END_SEARCH> q;
```

The per-quad metadata (`StructuredBuffer<uint4>` at index `pk >> 16`) holds the normal, tint, texture layer and sky light of
every traced quad; `LuminaRT/shaders/lib/lumina.hlsli` shows how to decode it. Geometry within about 64 blocks of the camera
is traced.

### Material table

`asuint(frame.frameMeta.w)` is a `ByteAddressBuffer` with one `uint` per block-texture layer (index = `uvw.z` of the terrain
vertex). The value is the material class, derived from the texture name by the engine:

`0 standard, 1 grass top, 2 leaves, 3 plant, 4 obsidian, 5 metal, 6 polished, 7 glass, 8 ice, 9 water, 10 cloth, 11 wood,
12 granular (dirt, sand, gravel), 13 emissive, 14 stone`

Use it to give each block family its own roughness, relief and foliage behaviour instead of guessing from the albedo.

### Scene encoding (optional HDR headroom)

The scene target is 8-bit sRGB. LuminaRT stores pack-drawn pixels as `radiance / 4` with alpha `0.5`, and the first compute stage
restores `rgb * 4` for pixels with alpha below 0.99 (pixels drawn by the engine, such as entities, keep alpha 1 and are read as
is). A pack that supplies `gbuffers_entities.hlsl` must scale effects that blend onto the packed scene the same way.
