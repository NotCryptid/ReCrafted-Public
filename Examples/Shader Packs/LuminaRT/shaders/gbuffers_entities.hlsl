// LuminaRT entity shader: like the engine's entity.hlsl, except that effects blended onto the pack's HDR-packed scene (weather, world
// border) are written at the scene encoding's scale, and opaque entities are shaded by the ray-traced scene: the sun's shadow from
// terrain, trees, buildings and other entities, and a little contact occlusion where a mob stands on the ground or between blocks.
// In the world they are written in the scene encoding (radiance / K, alpha L_SCENE_A) like everything the pack draws: an alpha of 1 under
// blended water would leave the water over them at alpha 1, never scaled back up, and they would show through as dark silhouettes.
// Entity models (players, later mobs): vertex-pulled quads from a structured buffer, textured through
// the bindless heap, alpha-tested, depth-tested. Positions arrive already in the space the caller's
// matrix expects (camera-relative world for the world pass, GUI pixels for the inventory doll) and
// lighting is baked into the vertex colour on the CPU, as the entity vertex shader does in vanilla.
//
// EntityRoot <-> EntityRoot (Sources/RCRender/EntityRenderer.swift), EVertex <-> EntityVertex.

#include "rootsig.hlsli"
#include "glint.hlsli"
#include "frame.hlsli"
#include "pack_config.hlsli"
#include "lib/lumina.hlsli"

struct EntityRoot {
    uint     unused0;   // dword 0 is reserved for indirect draws
    uint     vertices;  // heap index, StructuredBuffer<EVertex>
    uint     srgbOut;   // bit 0: the render target is sRGB; bit 1: additive draw (premultiplied output)
    uint     firstQuad; // first quad of this draw
    float4x4 viewProj;  // reversed Z
    GlintParams glint;  // dwords 20-27, see glint.hlsli
    uint     skyTex;    // dword 28: environment/end_sky.png (the end portal's base layer), heap index of a Texture2DArray
    float    gameTime;  // dword 29: (game time % 24000 + partial tick) / 24000, the `GameTime` global
    uint     frameConstants; // dword 30: heap index of the FrameConstants buffer, 0 in GUI models
    uint     blockTextures;  // dword 31: heap index of the block atlas (Texture2DArray) for alpha-tested shadow rays, 0 if none
};
ConstantBuffer<EntityRoot> g_entity : register(b0);

struct EVertex {
    float x, y, z;
    float u, v;
    uint  color;        // RGBA8, r in the low byte, sRGB-encoded
    uint  tex;          // heap index of a Texture2DArray
    uint  flags;        // bit 0 textured
    float dx, dy, dz;   // displacement since the previous frame (unused here, but part of the 48-byte stride)
    uint  mask;         // heap index of the dissolve mask (flags bit 16)
};

struct EntityOut {
    float4 position : SV_Position;
    float2 uv       : TEXCOORD0;
    float4 color    : COLOR0;
    nointerpolation uint tex   : TEXCOORD1;
    nointerpolation uint flags : TEXCOORD2;
    float4 clip     : TEXCOORD3;
    float3 relPos   : TEXCOORD4;   // camera-relative world position
    nointerpolation uint mask : TEXCOORD5;
};

static const uint kCorner[6] = { 0, 1, 2, 2, 3, 0 };

float3 EntitySrgbToLinear(float3 c) {
    return select(c <= 0.04045, c / 12.92, pow((c + 0.055) / 1.055, 2.4));
}

float3 EntityLinearToSrgb(float3 c) {
    return select(c <= 0.0031308, c * 12.92, 1.055 * pow(c, 1.0 / 2.4) - 0.055);
}

[RootSignature(RC_ROOTSIG)]
EntityOut EntityVS(uint vid : SV_VertexID) {
    StructuredBuffer<EVertex> verts = ResourceDescriptorHeap[g_entity.vertices];
    EVertex v = verts[(vid / 6 + g_entity.firstQuad) * 4 + kCorner[vid % 6]];
    EntityOut o;
    o.position = mul(g_entity.viewProj, float4(v.x, v.y, v.z, 1.0));
    o.uv = float2(v.u, v.v);
    float4 c = float4(v.color & 255, (v.color >> 8) & 255, (v.color >> 16) & 255, v.color >> 24) / 255.0;
    if ((g_entity.srgbOut & 1) != 0) c.rgb = EntitySrgbToLinear(c.rgb);
    o.color = c;
    o.tex = v.tex;
    o.flags = v.flags;
    o.mask = v.mask;
    o.clip = o.position;
    o.relPos = float3(v.x, v.y, v.z);
    return o;
}

// rendertype_end_portal.fsh: the end sky plus 15 (portal) or 16 (gateway) layers of end_portal.png, each sampled through the
// screen-space texture projection of the fragment, rotated, scaled and scrolled per layer, and tinted by COLORS[]. Done in
// gamma space like the original; the texture views are sRGB so the samples are converted back first.
static const float3 kEndPortalColors[16] = {
    float3(0.022087, 0.098399, 0.110818), float3(0.011892, 0.095924, 0.089485), float3(0.027636, 0.101689, 0.100326),
    float3(0.046564, 0.109883, 0.114838), float3(0.064901, 0.117696, 0.097189), float3(0.063761, 0.086895, 0.123646),
    float3(0.084817, 0.111994, 0.166380), float3(0.097489, 0.154120, 0.091064), float3(0.106152, 0.131144, 0.195191),
    float3(0.097721, 0.110188, 0.187229), float3(0.133516, 0.138278, 0.148582), float3(0.070006, 0.243332, 0.235792),
    float3(0.196766, 0.142899, 0.214696), float3(0.047281, 0.315338, 0.321970), float3(0.204675, 0.390010, 0.302066),
    float3(0.080955, 0.314821, 0.661491),
};

float3 EndPortalTexel(uint tex, float2 uv) {
    Texture2DArray<float4> t = ResourceDescriptorHeap[NonUniformResourceIndex(tex)];
    return EntityLinearToSrgb(saturate(t.Sample(g_pointWrap, float3(uv, 0)).rgb));
}

float3 EndPortalColor(float4 clip, uint portalTex, uint skyTex, float gameTime, int layers) {
    // projection_from_position: (x + w, y + w) / 2, z, w; textureProj divides by w.
    float4 p = float4(clip.x * 0.5 + clip.w * 0.5, clip.y * 0.5 + clip.w * 0.5, clip.z, clip.w);
    float3 color = EndPortalTexel(skyTex, p.xy / p.w) * kEndPortalColors[0];
    for (int k = 0; k < layers; k++) {
        float layer = k + 1;
        float deg = fmod((layer * layer * 4321.0 + layer * 9.0) * 2.0, 360.0);
        float cs = cos(radians(deg)), sn = sin(radians(deg));
        float s = (4.5 - layer / 4.0) * 2.0;
        float x = s * (p.x * cs - p.y * sn);
        float y = s * (p.x * sn + p.y * cs);
        x += p.w * (17.0 / layer);
        y += p.w * ((2.0 + layer / 1.5) * (gameTime * 1.5));
        float2 uv = float2(0.5 * x + 0.25 * p.w, 0.5 * y + 0.25 * p.w) / p.w;
        color += EndPortalTexel(portalTex, uv) * kEndPortalColors[k];
    }
    return saturate(color);
}

// Hurt / death red (flag bit 4) and the primed creeper's white flash (bit 5, strength in bits 12-15), mixed in gamma space like vanilla's
// OverlayTexture and scaled by the light baked into the vertex colour. Same as EntityApplyOverlay in the engine's entity.hlsl.
float3 EntityApplyOverlay(float3 rgb, float3 vertexRgb, uint flags) {
    bool srgb = (g_entity.srgbOut & 1) != 0;
    float3 g = srgb ? EntityLinearToSrgb(saturate(rgb)) : rgb;
    float light = max(vertexRgb.r, max(vertexRgb.g, vertexRgb.b));
    if (srgb) light = EntityLinearToSrgb(float3(saturate(light), 0, 0)).r;
    float3 oc = float3(1, 1, 1);
    float a = 1.0 - float((flags >> 12) & 15) / 15.0 * 0.75;
    if ((flags & 16) != 0) { oc = float3(1, 0, 0); a = 178.0 / 255.0; }
    g = lerp(oc * light, g, a);
    return srgb ? EntitySrgbToLinear(g) : g;
}

// Brightness factor from the ray-traced scene for an opaque entity fragment (1 = the vertex lighting as is). Entities have no normals,
// so the surface normal comes from the screen-space derivatives of the position. With capabilities.rtEntities the rays also see
// other entities; the origin is lifted off the surface so a model never shadows itself.
float EntityRTLight(EntityOut i) {
    ConstantBuffer<FrameConstants> frame = ResourceDescriptorHeap[g_entity.frameConstants];
    if (!LRTReady(frame) || g_entity.blockTextures == 0u) return 1.0;
    float dist = length(i.relPos);
    float fade = 1.0 - smoothstep(40.0, 64.0, dist);
    if (fade <= 0.0) return 1.0;
    float3 dx = ddx(i.relPos), dy = ddy(i.relPos);
    float3 N = cross(dx, dy);
    float nl = dot(N, N);
    if (nl < 1e-12) return 1.0;
    N *= rsqrt(nl);
    if (dot(N, -i.relPos) < 0.0) N = -N;
    LLight key = LKeyLight(frame);
#if RC_DLSS_RR
    float frameIdx = frame.prevCamDelta.w;
    float noise = frac(LIGN(i.position.xy, 0.0) + frameIdx * 0.61803398875);
    float noise2 = frac(LIGN(i.position.xy + 31.0, 0.0) + frameIdx * 0.75487766625);
#endif
    float3 P = i.relPos + N * 0.07;
    float shade = 1.0;
    float sunAmt = saturate(LLuma(key.color) / 2.4);
    float ndl = dot(N, key.dir);
    if (sunAmt > 0.01 && ndl > 0.0) {
#if RC_DLSS_RR
        float3 dir = LConeDir(key.dir, key.radius * 1.4, frac(float2(noise + 0.37, noise2 * 1.618)));
#else
        float3 dir = key.dir;   // no denoiser: a random ray per pixel would speckle and flicker
#endif
        float vis = LLuma(LShadowTransmit(frame, P, dir, 64.0, g_entity.blockTextures));
        shade *= 1.0 - (1.0 - vis) * 0.5 * sunAmt * smoothstep(0.0, 0.35, ndl);
    }
#if RC_DLSS_RR
    float3 aoDir = LCosineDir(N, frac(float2(noise2 + 0.21, noise + 0.77)));
#else
    float3 aoDir = N;
#endif
    float occ = LOcclusionRay(frame, P, aoDir, 1.5, g_entity.blockTextures);
    shade *= 1.0 - 0.5 * occ;
    return lerp(1.0, shade, fade);
}

// World draws go into the pack's scene target (linear, bit 0); menu and inventory models (no frame constants) stay as they are.
float4 EntityOpaqueOut(float3 c) {
    if (g_entity.frameConstants != 0u && (g_entity.srgbOut & 1) != 0) return float4(c / L_SCENE_K, L_SCENE_A_ENTITY);
    return float4(c, 1.0);
}

[RootSignature(RC_ROOTSIG)]
float4 EntityPS(EntityOut i) : SV_Target0 {
    if ((g_entity.srgbOut & 128) != 0) {
        // Glow outline silhouette: every opaque texel becomes the outline colour in the vertex colour.
        float ta = i.color.a;
        if (i.flags & 1) {
            Texture2DArray<float4> tx = ResourceDescriptorHeap[NonUniformResourceIndex(i.tex)];
            ta *= tx.Sample(g_pointWrap, float3(i.uv, 0)).a;
        }
        if (ta < 0.1) discard;
        return float4(i.color.rgb, 1.0);
    }
    if ((g_entity.srgbOut & 96) != 0) {
        float3 g = EndPortalColor(i.clip, i.tex, g_entity.skyTex, g_entity.gameTime, (g_entity.srgbOut & 64) != 0 ? 16 : 15);
        return EntityOpaqueOut((g_entity.srgbOut & 1) != 0 ? EntitySrgbToLinear(g) : g);
    }
    float4 c = i.color;
    if (i.flags & 65536) {
        // The dying dragon: dragon_exploding.png eats the model as the vertex alpha falls, the rest stays solid.
        Texture2DArray<float4> dm = ResourceDescriptorHeap[NonUniformResourceIndex(i.mask)];
        if (c.a < dm.Sample(g_pointWrap, float3(i.uv, 0)).a) discard;
        c.a = 1.0;
    }
    if (i.flags & 1) {
        Texture2DArray<float4> t = ResourceDescriptorHeap[NonUniformResourceIndex(i.tex)];
        c *= t.Sample(g_pointWrap, float3(i.uv, 0));
    }
    // Bit 11, the solid part of a translucent quad (cutout pass): only its fully opaque texels, the blended pass draws the rest.
    if ((i.flags & 2048) != 0 && (g_entity.srgbOut & 12) == 0 && c.a < 0.996) discard;
    if ((i.flags & 48) != 0) c.rgb = EntityApplyOverlay(c.rgb, i.color.rgb, i.flags);
    if ((g_entity.srgbOut & 8) != 0) {
        // Glint draw (additive blend): only where the base texel passes the cutout.
        if (c.a < 0.1) discard;
        bool scene = g_entity.frameConstants != 0u && (g_entity.srgbOut & 1) != 0;
        float k = scene ? 1.0 / L_SCENE_K : 1.0;
        float aOut = scene ? 0.0 : 1.0;
        if ((i.flags & 1024) != 0) return float4(c.rgb * i.color.a * k, aOut);   // energy swirl (the wither's power layer)
        uint kind = (i.flags >> 8) & 3;
        float3 add = kind == 2 ? GlintAdd(g_entity.glint, g_entity.glint.armorTex, i.uv, 0.16)
                   : kind == 3 ? GlintAdd(g_entity.glint, g_entity.glint.itemTex, i.uv, 0.5)
                               : GlintAdd(g_entity.glint, g_entity.glint.itemTex, i.uv, g_entity.glint.itemScale);
        // Vanilla adds in gamma space; on an sRGB target the unconverted value is the closest linear add for mid-tones.
        return float4(add * k, aOut);
    }
    if ((g_entity.srgbOut & 2) != 0) {
        // world_border.fsh discards only clear texels; the blend is ONE, ONE, so premultiply here.
        if (c.a == 0.0) discard;
        return float4(c.rgb * c.a * (1.0 / 4.0), c.a);
    }
    if ((g_entity.srgbOut & 16) != 0) {
        // Block breaking (rendertype_crumbling): vanilla blends DST_COLOR, SRC_COLOR in gamma space, giving
        // 2 * src * dst. The texture samples as linear here, so recover its gamma value; on an sRGB target the
        // fixed-function blend is linear, so emit the linear factor that reproduces the gamma-space result.
        if (c.a < 0.1) discard;
        float3 g = EntityLinearToSrgb(saturate(c.rgb));
        float3 outc = (g_entity.srgbOut & 1) != 0 ? 0.5 * pow(2.0 * g, 2.2) : g;
        // crumbling replaces the alpha: keep the scene encoding's
        return float4(outc, g_entity.frameConstants != 0u ? L_SCENE_A : 1.0);
    }
    if ((g_entity.srgbOut & 4) != 0) {
        // Weather: ordinary alpha blending.
        if (c.a < 0.004) discard;
        if (g_entity.frameConstants != 0u && c.r > c.b * 0.8) {
            // snowflakes (the rain texture is blue): white, lit by the sky
            ConstantBuffer<FrameConstants> wf = ResourceDescriptorHeap[g_entity.frameConstants];
            float3 lit = LAmbient(float3(0, 1, 0), wf, LKeyLight(wf)) * 1.6 + 0.02;
            return float4(LLuma(c.rgb) * lit / L_SCENE_K, c.a * 0.85);
        }
        // rain / snow streaks: softer and less saturated than vanilla's flat blue so a downpour reads as mist, not noise
        float l = dot(c.rgb, float3(0.3, 0.59, 0.11));
        return float4(lerp(float3(l, l, l), c.rgb, 0.45) * (0.42 / 4.0), c.a * 0.8);   // /4 = L_SCENE_K
    }
    if (c.a < 0.1) discard;
    if (g_entity.frameConstants != 0u) c.rgb *= EntityRTLight(i);
    return EntityOpaqueOut(c.rgb);
}
