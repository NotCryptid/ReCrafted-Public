// LuminaRT entity shader: identical to the engine's entity.hlsl except that effects blended onto the pack's HDR-packed scene
// (weather, world border) are written at the scene encoding's scale. Opaque entities stay raw (alpha 1 marks them as such).
// Entity models (players, later mobs): vertex-pulled quads from a structured buffer, textured through
// the bindless heap, alpha-tested, depth-tested. Positions arrive already in the space the caller's
// matrix expects (camera-relative world for the world pass, GUI pixels for the inventory doll) and
// lighting is baked into the vertex colour on the CPU, as the entity vertex shader does in vanilla.
//
// EntityRoot <-> EntityRoot (Sources/RCRender/EntityRenderer.swift), EVertex <-> EntityVertex.

#include "rootsig.hlsli"
#include "glint.hlsli"

struct EntityRoot {
    uint     unused0;   // dword 0 is reserved for indirect draws
    uint     vertices;  // heap index, StructuredBuffer<EVertex>
    uint     srgbOut;   // bit 0: the render target is sRGB; bit 1: additive draw (premultiplied output)
    uint     firstQuad; // first quad of this draw
    float4x4 viewProj;  // reversed Z
    GlintParams glint;  // dwords 20-27, see glint.hlsli
    uint     skyTex;    // dword 28: environment/end_sky.png (the end portal's base layer), heap index of a Texture2DArray
    float    gameTime;  // dword 29: (game time % 24000 + partial tick) / 24000, the `GameTime` global
    uint     pad0, pad1;
};
ConstantBuffer<EntityRoot> g_entity : register(b0);

struct EVertex {
    float x, y, z;
    float u, v;
    uint  color;        // RGBA8, r in the low byte, sRGB-encoded
    uint  tex;          // heap index of a Texture2DArray
    uint  flags;        // bit 0 textured
};

struct EntityOut {
    float4 position : SV_Position;
    float2 uv       : TEXCOORD0;
    float4 color    : COLOR0;
    nointerpolation uint tex   : TEXCOORD1;
    nointerpolation uint flags : TEXCOORD2;
    float4 clip     : TEXCOORD3;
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
    o.clip = o.position;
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

[RootSignature(RC_ROOTSIG)]
float4 EntityPS(EntityOut i) : SV_Target0 {
    if ((g_entity.srgbOut & 96) != 0) {
        float3 g = EndPortalColor(i.clip, i.tex, g_entity.skyTex, g_entity.gameTime, (g_entity.srgbOut & 64) != 0 ? 16 : 15);
        return float4((g_entity.srgbOut & 1) != 0 ? EntitySrgbToLinear(g) : g, 1.0);
    }
    float4 c = i.color;
    if (i.flags & 1) {
        Texture2DArray<float4> t = ResourceDescriptorHeap[NonUniformResourceIndex(i.tex)];
        c *= t.Sample(g_pointWrap, float3(i.uv, 0));
    }
    if ((g_entity.srgbOut & 8) != 0) {
        // Glint draw (additive blend): only where the base texel passes the cutout.
        if (c.a < 0.1) discard;
        uint kind = (i.flags >> 8) & 3;
        float3 add = kind == 2 ? GlintAdd(g_entity.glint, g_entity.glint.armorTex, i.uv, 0.16)
                   : kind == 3 ? GlintAdd(g_entity.glint, g_entity.glint.itemTex, i.uv, 0.5)
                               : GlintAdd(g_entity.glint, g_entity.glint.itemTex, i.uv, g_entity.glint.itemScale);
        // Vanilla adds in gamma space; on an sRGB target the unconverted value is the closest linear add for mid-tones.
        return float4(add, 1.0);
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
        return float4(outc, 1.0);
    }
    if ((g_entity.srgbOut & 4) != 0) {
        // Weather: ordinary alpha blending.
        if (c.a < 0.004) discard;
        // rain / snow streaks: softer and less saturated than vanilla's flat blue so a downpour reads as mist, not noise
        float l = dot(c.rgb, float3(0.3, 0.59, 0.11));
        return float4(lerp(float3(l, l, l), c.rgb, 0.45) * (0.42 / 4.0), c.a * 0.8);   // /4 = L_SCENE_K
    }
    if (c.a < 0.1) discard;
    return float4(c.rgb, 1.0);
}
