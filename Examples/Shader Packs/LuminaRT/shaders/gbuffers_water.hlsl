// LuminaRT water: procedural ripples, Fresnel sky + ray-traced reflections, sun glitter, sky-tinted body colour and aerial perspective.
#include "pack_config.hlsli"
#include "common.hlsli"
#include "lib/lumina.hlsli"

#ifndef WATER_FLOW
#define WATER_FLOW 1
#endif
#ifndef WATER_CLARITY
#define WATER_CLARITY 0.45
#endif
#ifndef WATER_DEPTH_TINT
#define WATER_DEPTH_TINT 1.0
#endif

struct VSOut {
    float4 position : SV_Position;
    float3 uvw      : TEXCOORD0;
    float  shade    : TEXCOORD1;
    float2 light    : TEXCOORD2;
    float  dist     : TEXCOORD3;
    float3 tint     : TEXCOORD4;
    float3 relPos   : TEXCOORD5;
    float3 normal   : TEXCOORD6;
    float3 worldPos : TEXCOORD7;
    nointerpolation uint flags : TEXCOORD8;
};

static const float kFaceShade[6] = { 0.50, 1.00, 0.80, 0.80, 0.60, 0.60 };
float3 SRGBToLinear(float3 c) { return pow(max(c, 0.0), 2.2); }
float3 LinearToSRGB(float3 c) { c = saturate(c); return select(c <= 0.0031308, c * 12.92, 1.055 * pow(c, 1.0 / 2.4) - 0.055); }
int SignExtend5(uint v) { return (v & 16) != 0 ? int(v | 0xFFFFFFE0u) : int(v & 31u); }

[RootSignature(RC_ROOTSIG)]
VSOut TerrainVS(uint vid : SV_VertexID) {
    StructuredBuffer<SectionRecord> records = ResourceDescriptorHeap[g_root.records];
    ByteAddressBuffer geometry = ResourceDescriptorHeap[g_root.geometry];
    ConstantBuffer<FrameConstants> frame = ResourceDescriptorHeap[g_root.frameConstants];

    uint slot, bucket;
    UnpackDrawConstant(g_root.drawConstant, slot, bucket);
    SectionRecord r = records[slot];

    uint start = 0;
    for (uint b = 0; b < bucket; b++) start += BucketCount(r, b);

    uint quad = r.quadBase + start + vid / 4;
    uint4 qa = geometry.Load4(quad * 32);
    uint4 qb = geometry.Load4(quad * 32 + 16);

    float3 base = float3(qa.x & 511, (qa.x >> 9) & 511, (qa.x >> 18) & 511) / 16.0;
    uint rot = (qa.x >> 27) & 3;
    uint overlay = (qa.x >> 29) & 1;
    uint flipDiag = (qa.x >> 30) & 1;
    uint noShade = (qa.x >> 31) & 1;
    float pw = float(qa.y & 511) / 16.0, ph = float((qa.y >> 9) & 511) / 16.0;
    uint face = (qa.y >> 18) & 15;
    uint texture = qa.z & 0xFFFF;
    float4 uvr = float4((qa.z >> 16) & 31, (qa.z >> 21) & 31, qa.w & 31, (qa.w >> 5) & 31);
    float3 tintSRGB = float3((qb.x >> 16) & 255, (qb.x >> 8) & 255, qb.x & 255) / 255.0;

    uint passFilter = g_root.layerMask & 0x300;
    bool backCopy = ((qb.x >> 24) & 1) != 0;
    bool skipQuad = (passFilter == 0x100 && !backCopy) || (passFilter == 0x200 && backCopy);

    uint corner = ((vid & 3) + flipDiag) & 3;
    uint2 c = uint2(corner == 1 || corner == 2 ? 1 : 0, corner >= 2 ? 1 : 0);

    float3 local;
    float2 f;
    float shade = 1.0;
    uint lightIndex = 0;
    float3 nrm = float3(0, 1, 0);

    if (face < 6) {
        if (kMirrorU[face] != 0) c.x = 1 - c.x;
        lightIndex = c.y == 0 ? c.x : 3 - c.x;
        float3 subOff = float3(float(SignExtend5((qa.w >> 10) & 31)), float(SignExtend5((qa.w >> 15) & 31)), float(SignExtend5((qa.w >> 20) & 31))) / 32.0;
        local = base + subOff + float3(kAxisU[face]) * (float(c.x) * pw) + float3(kAxisV[face]) * (float(c.y) * ph);
        static const uint kFlipU[6] = { 0, 0, 1, 0, 0, 1 };
        static const uint kFlipV[6] = { 1, 0, 1, 1, 1, 1 };
        f = float2(kFlipU[face] ? 1 - c.x : c.x, kFlipV[face] ? 1 - c.y : c.y);
        shade = noShade != 0 ? 1.0 : kFaceShade[face];
        nrm = float3(kNormal[face]);
    } else if (face == 10) {
        c.x = 1 - c.x;
        lightIndex = c.y == 0 ? c.x : 3 - c.x;
        float h00 = float(qb.w & 255) / 128.0, h10 = float((qb.w >> 8) & 255) / 128.0;
        float h11 = float((qb.w >> 16) & 255) / 128.0, h01 = float((qb.w >> 24) & 255) / 128.0;
        float hy = (c.y == 0) ? (c.x == 0 ? h00 : h10) : (c.x == 0 ? h01 : h11);
        local = base + float3(float(c.x), hy - 0.001, float(c.y));
        f = float2(float(c.x), float(c.y));
        nrm = normalize(float3(h00 - h10 + h01 - h11, 2.0, h00 - h01 + h10 - h11));
    } else {
        uint sideFace = min(max(face - 9, 2u), 5u);
        if (kMirrorU[sideFace] != 0) c.x = 1 - c.x;
        lightIndex = c.y == 0 ? c.x : 3 - c.x;
        float h0 = float(qb.w & 255) / 128.0, h1 = float((qb.w >> 8) & 255) / 128.0;
        float hy = c.y == 0 ? 0.0 : (c.x == 0 ? h0 : h1);
        local = base + float3(kAxisU[sideFace]) * float(c.x) + float3(0, hy, 0) - float3(kNormal[sideFace]) * 0.001;
        float u = (sideFace == 2 || sideFace == 5) ? float(c.x) : 1.0 - float(c.x);
        f = float2(0.5 * u, 0.5 * (1.0 - hy));
        shade = kFaceShade[sideFace];
        nrm = float3(kNormal[sideFace]);
    }

    uint cvFinal = ((lightIndex < 2 ? qb.y : qb.z) >> ((lightIndex & 1) * 12)) & 0xFFF;
    float sky = float((cvFinal >> 2) & 31) / 30.0;
    float blk = float((cvFinal >> 7) & 31) / 30.0;
    float2 uv = (uvr.xy + (uvr.zw - uvr.xy) * f) / 16.0;

    float lodScale = max(1.0, float(r.scale));
    float3 rel = float3(r.origin - frame.cameraBlock.xyz) - frame.cameraFrac.xyz + local * lodScale;
    float3 wpos = float3(r.origin & 1023) + local * lodScale;

    VSOut o;
    o.position = mul(frame.viewProj, float4(rel, 1.0));
    if (skipQuad) o.position = float4(0, 0, -1, 1);
    o.uvw = float3(uv, float(texture));
    o.shade = shade;
    o.light = float2(sky, blk);
    o.dist = length(rel);
    o.tint = SRGBToLinear(tintSRGB);
    o.relPos = rel;
    o.normal = nrm;
    o.worldPos = wpos;
    o.flags = overlay | ((r.level & 15) << 1);
    return o;
}

// Procedural ripple height field; returns the surface slope (dh/dx, dh/dz).
float2 RippleSlope(float2 p, float t) {
    float2 s = 0.0;
    // Large, slow swell
    float2 d1 = normalize(float2(0.86, 0.51)), d2 = normalize(float2(-0.38, 0.92)), d3 = normalize(float2(0.12, -0.99)), d4 = normalize(float2(-0.95, -0.31));
    float ph;
    ph = dot(p, d1) * 0.55 + t * 0.9;  s += d1 * cos(ph) * 0.55 * 0.55;
    ph = dot(p, d2) * 0.95 + t * 1.25; s += d2 * cos(ph) * 0.38 * 0.95;
    // Fine, fast ripples
    ph = dot(p, d3) * 2.3 + t * 2.1 + sin(dot(p, d1) * 0.8) * 1.6;  s += d3 * cos(ph) * 0.20 * 2.3;
    ph = dot(p, d4) * 3.7 - t * 2.6 + sin(dot(p, d2) * 1.3) * 1.2;  s += d4 * cos(ph) * 0.12 * 3.7;
    ph = dot(p, d1 + d3) * 6.1 + t * 3.3;                            s += normalize(d1 + d3) * cos(ph) * 0.06 * 6.1;
    return s;
}

// Glass, ice, slime, honey: translucent solids. No ripples; Fresnel sky reflection and a narrow sun glint on top of the tinted body.
float4 GlassColor(VSOut i, float4 c, ConstantBuffer<FrameConstants> frame, LLight key, float3 V, float skyVis) {
    float3 n = normalize(i.normal);
    float ndv = saturate(dot(n, V));
    float fr = 0.04 + 0.96 * pow(1.0 - ndv, 5.0);
    float3 R = reflect(-V, n);
    float3 env = LSky(R, frame, 4, 2);
    float3 amb = LAmbient(n, frame, key);
    float3 body = c.rgb * (amb * lerp(0.1, 1.0, skyVis) * 0.9 * (0.6 + 0.4 * i.shade) + key.color * saturate(dot(n, key.dir)) * 0.5 * smoothstep(0.15, 0.7, i.light.x));
    body += c.rgb * float3(1.0, 0.58, 0.24) * pow(i.light.y, 2.2) * 2.0;
    float3 H = normalize(key.dir + V);
    float ndh = saturate(dot(n, H));
    float a2 = pow(0.06, 4.0);
    float dd = ndh * ndh * (a2 - 1.0) + 1.0;
    float3 glint = key.color * min(a2 / (L_PI * dd * dd + 1e-6), 300.0) * 0.02 * saturate(dot(n, key.dir)) * skyVis;
    float3 lit = lerp(body, env * lerp(0.15, 1.0, skyVis), fr) + glint;
    float vf = LVanillaFog(i.dist, frame);
    if (frame.settings.z > 0.5 || frame.fogColor.w > 0.5) lit = LApplyFog(lit, i.dist, normalize(i.relPos), frame, vf);
    float dripM = 0.0;
#if RAIN_DRIPS
    {
        float rn = LWetness(frame) * LRainExposure(frame, i.worldPos, n, i.light.x);
        if (rn > 0.02 && abs(n.y) < 0.5) {
            float bead;
            float wk = saturate(rn * 1.6);
            float4 dr = LRainDrips(i.worldPos, n, frame.fog.z, saturate(rn * 1.4), bead);
            float beadM = bead * wk;
            float trailM = max(dr.w * wk - beadM, 0.0);
            // beads refract what is behind them: dark body, bright sky rim; the thin trails bend the light a little
            lit = lerp(lit, lit * 0.40 + env * 0.55 + 0.05, beadM);
            lit = lerp(lit, lit * 0.62 + env * 0.20, trailM);
            dripM = max(beadM * 0.95, trailM * 0.5);
        }
    }
#endif
    float alpha = min(max(max(c.a, fr * 0.9), dripM * 0.9), 0.965);
    return float4(lit / L_SCENE_K, alpha);
}

// Caustic web cast on sunlit shallow floors: bright contour lines of two drifting noise layers.
float LCausticWeb(float2 p, float t) {
    float a = LNoise3(float3(p * 1.7, t * 0.35));
    float b = LNoise3(float3(p * 2.9 + 7.3, t * 0.5 + 3.0));
    return pow(saturate(1.0 - abs(a + b - 1.0) * 2.4), 5.0);
}

float4 WaterColor(VSOut i) {
    ConstantBuffer<FrameConstants> frame = ResourceDescriptorHeap[g_root.frameConstants];
    Texture2DArray<float4> blocks = ResourceDescriptorHeap[g_root.blockTextures];
    float4 c = blocks.Sample(g_pointWrap, i.uvw);
    if (c.a < 0.02) discard;
    c.rgb *= i.tint;

    float t = frame.fog.z;
    float3 n = normalize(i.normal);
    float dist = i.dist;
    float3 V = -normalize(i.relPos);
    LLight key = LKeyLight(frame);
    float skyL = i.light.x;
    float skyVis = skyL * skyL;
    bool topFace = n.y > 0.7;
    bool sideFace = abs(n.y) < 0.5;
    // a wall's vertex light is sampled in the (often solid, unlit) block beside it, which made thin-sheet edges and pool walls near black
    if (sideFace && skyL < 0.6) skyVis = lerp(skyVis, 0.45, 0.8);

    uint mat = LMaterial(frame, uint(i.uvw.z + 0.5));
    if (mat != MAT_WATER) return GlassColor(i, c, frame, key, V, skyVis);

    // Submerged: the far walls of the water body are just more water, so they must not paint a dark band over the underwater fog
    if (!topFace && frame.frameMeta.z > 0.5 && frame.frameMeta.z < 1.5 && mat == MAT_WATER) discard;
    // The eyes are under the surface looking up: a bright Snell window onto the sky, total internal reflection (the underwater fog) outside it
    if (topFace && frame.frameMeta.z > 0.5 && frame.frameMeta.z < 1.5 && V.y < 0.0) {
        float2 sl = 0.0;
#if WATER_WAVES
        sl = RippleSlope(i.worldPos.xz, t) * float(WATER_WAVE_HEIGHT) * 0.5;
#endif
        float3 nb = normalize(float3(sl.x, -1.0, sl.y));
        float3 rd = refract(-V, nb, 1.333);
        float3 fogC = LUnderwaterFog(frame);
        float3 colU = fogC * 0.9;
        if (dot(rd, rd) > 0.01) {
            float3 skyC = LSky(normalize(float3(rd.x, max(rd.y, 0.05), rd.z)), frame, 5, 2);
            float edge = smoothstep(0.0, 0.25, rd.y);
            colU = lerp(colU, skyC * c.rgb * 3.2 * float3(0.85, 1.0, 1.0) + fogC * 0.3, edge);
            colU += key.color * 0.35 * pow(saturate(dot(rd, key.dir)), 48.0) * edge;   // soft sun glow, no hard disc (it would ring through the ripples)
        }
        return float4(colU / L_SCENE_K, 1.0);
    }

    // Flow: on a top face the corner heights slope downhill along the current, so the normal's horizontal part gives its direction and speed
    float2 flowDir = float2(0.0, 0.0);
    float flowAmt = 0.0;
    if (topFace) {
        float fl = length(n.xz);
        if (fl > 0.025) { flowDir = n.xz / fl; flowAmt = saturate(fl * 7.0); }
    }

    // Calm ponds: four horizontal rays from the surface; a shore within a few blocks on most sides means a small, sheltered pool
    float calm = 0.0;
    if (topFace && LRTReady(frame) && dist < 70.0 && flowAmt < 0.05) {
        float3 p0 = i.relPos + float3(0.0, 0.07, 0.0);
        float hits = 0.0;
        hits += (dot(LShadowTransmit(frame, p0, float3(1, 0, 0), 5.5, g_root.blockTextures), 1.0) < 0.1) ? 1.0 : 0.0;
        hits += (dot(LShadowTransmit(frame, p0, float3(-1, 0, 0), 5.5, g_root.blockTextures), 1.0) < 0.1) ? 1.0 : 0.0;
        hits += (dot(LShadowTransmit(frame, p0, float3(0, 0, 1), 5.5, g_root.blockTextures), 1.0) < 0.1) ? 1.0 : 0.0;
        hits += (dot(LShadowTransmit(frame, p0, float3(0, 0, -1), 5.5, g_root.blockTextures), 1.0) < 0.1) ? 1.0 : 0.0;
        calm = smoothstep(1.5, 3.0, hits);
    }
    float roughSlope = 0.0;
#if WATER_WAVES
    if (topFace) {
        float amp = float(WATER_WAVE_HEIGHT) * 0.50;
        float2 sl = RippleSlope(i.worldPos.xz, t);
#if WATER_FLOW
        if (flowAmt > 0.02) {
            // Current: the ripple field is advected along the flow (two phases cross-faded so it never stretches), stretched along it
            float spd = 0.8 + 2.4 * flowAmt;
            float2 perp = float2(-flowDir.y, flowDir.x);
            float2 pw = i.worldPos.xz;
            float2 pa = flowDir * (dot(pw, flowDir) * 0.6) + perp * dot(pw, perp);
            float ph0 = frac(t * 0.9), ph1 = frac(t * 0.9 + 0.5);
            float w0 = 1.0 - abs(2.0 * ph0 - 1.0), w1 = 1.0 - abs(2.0 * ph1 - 1.0);
            float2 s0 = RippleSlope(pa - flowDir * (ph0 * 1.1 * spd), t);
            float2 s1 = RippleSlope(pa - flowDir * (ph1 * 1.1 * spd) + 3.7, t);
            sl = lerp(sl, (s0 * w0 + s1 * w1) * (1.0 + 0.6 * flowAmt), saturate(flowAmt * 3.0));
        }
#endif
        float fade = 1.0 - smoothstep(40.0, 150.0, dist);   // far ripples would only alias
        sl *= amp * fade * lerp(1.0, 0.10, calm);
        float rainL = LRainLevel(frame);
        rainL *= smoothstep(0.86, 0.97, i.light.x);
        if (rainL > 0.02) sl += LRainRipple(i.worldPos.xz, t) * rainL * 1.1 * lerp(1.0, 0.0, smoothstep(30.0, 90.0, dist));
        n = normalize(float3(-sl.x, 1.0, -sl.y));
        roughSlope = length(sl);
    }
#endif

    // Falling water: streaks of foam and glints racing down the face
    float fallFoam = 0.0;
#if WATER_FLOW
    if (sideFace) {
        float2 tang = normalize(float2(-n.z, n.x) + float2(1e-4, 0.0));
        float u = dot(i.worldPos.xz, tang);
        float a = LNoise3(float3(u * 3.2, i.worldPos.y * 0.8 + t * 5.5, 1.7));
        float b = LNoise3(float3(u * 7.5 + 4.0, i.worldPos.y * 1.5 + t * 7.4, 5.1));
        // The wall of a pool or a lake edge is mostly still water: only a faint, slow shimmer; a real waterfall column reads through its
        // brighter, faster streaks (they sit higher in the noise), not through a white curtain on every wall.
        fallFoam = smoothstep(0.66, 0.97, saturate(a * 0.65 + b * 0.5 - 0.12)) * 0.40;
        n = normalize(n + float3(tang.x, 0.0, tang.y) * (b - 0.5) * 0.16);
        roughSlope = max(roughSlope, 0.05);
    }
#endif

    // Depth below the surface (ray-traced when available): drives absorption tint, shoreline fade and foam
    float depthBelow = 14.0;
    float3 floorAlb = 0.0;
    bool sawFloor = false;
#if RT_REFLECTIONS
    if (topFace && LRTReady(frame) && dist < 80.0) {
        float3 rd = refract(-V, n, 0.75);
        rd.y = min(rd.y, -0.08);
        rd = normalize(rd);
        // start just under the surface: flowing sheets of water are often shallower than 0.12 block, and a ray that starts inside the floor
        // block finds nothing and the whole sheet would be treated as a bottomless (dark navy, opaque) pool
        float3 o = i.relPos - float3(0.0, 0.02, 0.0);
        float acc = 0.0;
        [loop]
        for (int k = 0; k < 3; k++) {
            LRTHit h = LTraceClosest(frame, o, rd, 24.0, g_root.blockTextures);
            if (!h.hit) break;
            if (LMaterial(frame, h.layer) == MAT_WATER) { o += rd * (h.t + 0.02); acc += h.t + 0.02; continue; }
            depthBelow = (acc + h.t) * (-rd.y) + 0.02;   // vertical depth
            floorAlb = h.albedo;
            sawFloor = true;
            break;
        }
    }
#endif

    // A wall is a thin veil in front of the water body: it does not get the abyss of a deep top face
    if (sideFace) { depthBelow = 2.0; floorAlb = 0.0; sawFloor = false; }

    float ringGlow = 0.0;
    if (topFace) {
        float2 absXZ = float2(frame.cameraBlock.x, frame.cameraBlock.z) + frame.cameraFrac.xz + i.relPos.xz;
        float2 es = LWaterEvents(frame, absXZ, t);
        n = normalize(n + float3(-es.x, 0.0, -es.y));
        roughSlope += length(es) * 0.6;
        ringGlow = saturate(length(es) * 1.6);
    }

    float ndv = saturate(dot(n, V));
    float fresnel = 0.02 + 0.98 * pow(1.0 - ndv, 3.2);   // grazing views of far water turn into a mirror
    float3 R = reflect(-V, n);
    if (R.y < 0.02) R.y = 0.02 + (0.02 - R.y) * 0.3;   // never reflect below the horizon
    R = normalize(R);

    // Reflection: sky, then (when ray tracing is up) the shore, trees and hills seen in the water
    float3 env = LSky(R, frame, 6, 2);
    float3 refl = env;
    float3 ambient = LAmbient(float3(0, 1, 0), frame, key);
#if RT_REFLECTIONS
    if (topFace && LRTReady(frame) && dist < 90.0) {
        LRTHit h = LTraceClosest(frame, i.relPos + float3(0, 0.05, 0), R, 120.0, g_root.blockTextures);
        if (h.hit) {
            float3 hc = LShadeHit(h, frame, key, ambient);
            float hz = 1.0 - smoothstep(40.0, 110.0, h.t + dist);
            float3 hf = LApplyFog(hc, h.t, R, frame, 0.0);
            refl = lerp(env, hf, hz);
        }
    }
#endif

    // Sun glitter: GGX lobe around the mirror direction, broken up by the ripples
    float3 H = normalize(key.dir + V);
    float ndh = saturate(dot(n, H));
    float rough = clamp(0.04 + roughSlope * 0.9, 0.03, 0.35);
    float a2 = rough * rough * rough * rough;
    float dd = ndh * ndh * (a2 - 1.0) + 1.0;
    float D = a2 / (L_PI * dd * dd + 1e-6);
    float3 glitter = 0.0;
#if WATER_CAUSTICS
    glitter = key.color * min(D, 1200.0) * 0.012 * saturate(dot(n, key.dir)) * (0.02 + 0.98 * pow(1.0 - saturate(dot(V, H)), 5.0));
#endif
    glitter *= smoothstep(0.0, 0.08, key.dir.y) * skyVis;

    // Body colour (Beer-Lambert): light is absorbed with depth, red first; the biome tint decides what is scattered back.
    // Shallows stay clear and show the lit floor, deeper water gains a rich tinted body and goes nearly opaque and dark.
    float tintK = float(WATER_DEPTH_TINT);
    float sigmaA = lerp(0.95, 0.30, saturate(float(WATER_CLARITY)));            // opacity per block of depth
    float3 amb = LAmbient(float3(0, 1, 0), frame, key);
    float3 tintC = c.rgb;
    float3 skyIn = amb * lerp(0.15, 1.0, skyVis) + key.color * 0.3 * saturate(key.dir.y) * skyVis;
    float3 absorb = exp(-depthBelow * float3(0.55, 0.17, 0.10) * tintK);
    float3 deepCol = tintC * float3(0.20, 0.55, 0.70) * (skyIn * 0.40 + 0.022 * saturate(key.dir.y * 2.0 + 0.4)) + tintC * 0.006;
    float dl = LLuma(deepCol);
    deepCol = max(lerp(float3(dl, dl, dl), deepCol, 1.0 + 0.45 * tintK), 0.0);
    deepCol *= lerp(1.0, 0.45, saturate((depthBelow - 4.0) / 22.0));            // the abyss darkens
    float3 floorLit = floorAlb * skyIn * 0.9 * absorb;
    float3 body = lerp(deepCol, floorLit + deepCol * (1.0 - absorb) * 0.7, sawFloor ? saturate(absorb.g * 1.1) : 0.0);
    // sun-lit shallows glow turquoise (light scattered by the water column over a bright floor)
    float shallowGlow = exp(-depthBelow * 0.55) * saturate(key.dir.y) * skyVis;
    body += tintC * float3(0.15, 0.85, 0.75) * key.color * shallowGlow * 0.10;
    // thin wave crests against a low sun transmit a little light
    float backlit = pow(saturate(dot(-V, key.dir) * 0.5 + 0.5), 4.0) * saturate(roughSlope * 2.0) * saturate(key.dir.y * 3.0);
    body += tintC * float3(0.2, 0.9, 0.7) * key.color * backlit * 0.12 * skyVis;

    if (sideFace) {
        // lit, translucent water seen from the side (a pool wall, the face of a lake above a shore): sky-tinted body, no dark navy slab
        float3 tintN = tintC / max(max(tintC.r, tintC.g), max(tintC.b, 1e-3));   // the hue of the biome water without its (very dark) value
        body = lerp(float3(0.38, 0.78, 0.92), tintN * 0.9, 0.35) * (skyIn * 0.95 + 0.012) + deepCol * 0.25;
    }
    float reflGlow = ringGlow;
    float reflW = saturate(fresnel * 1.15) * lerp(0.35, 1.0, skyVis);
    float3 lit = lerp(body, refl, reflW) + glitter;
    lit += (env * 0.35 + key.color * 0.06 * skyVis + 0.015) * reflGlow;   // ripple crests catch the sky

    float vanillaFog = LVanillaFog(dist, frame);
    if (frame.settings.z > 0.5 || frame.fogColor.w > 0.5)
        lit = LApplyFog(lit, dist, normalize(i.relPos), frame, vanillaFog);

    float foam = sawFloor ? smoothstep(0.30, 0.02, depthBelow) * (0.55 + 0.45 * LNoise3(float3(i.worldPos.xz * 2.6, t * 0.6))) : 0.0;
    foam = max(foam, fallFoam * 0.8);
    float3 foamCol = (float3(0.9, 0.93, 0.95) * skyIn * 1.4 + key.color * 0.5 * skyVis) * 0.9;
    lit = lerp(lit, foamCol, saturate(foam) * 0.30);

    // Opacity: 1 - exp(-sigma * depth), never below a faint veil, so big lakes and oceans read as solid water and shallows stay see-through
    float opaq = 1.0 - exp(-depthBelow * sigmaA);
    float alpha = max(opaq, lerp(0.22, 0.10, saturate(float(WATER_CLARITY))));
    alpha = lerp(alpha, 0.97, saturate(fresnel * 1.3));
    alpha = max(alpha, saturate(foam) * 0.85);
    if (sideFace) alpha = max(lerp(0.50, 0.90, saturate(fresnel * 1.4)), saturate(foam) * 0.8);
#if WATER_CAUSTICS
    // sunlit caustics on the shallow floor: added back through the translucent surface (divided by alpha so they survive blending)
    if (sawFloor && topFace) {
        float cw = LCausticWeb(i.worldPos.xz, t) * exp(-depthBelow * 0.9) * saturate(key.dir.y * 2.0) * skyVis * (1.0 - smoothstep(30.0, 60.0, dist));
        lit += (floorAlb * 0.5 + 0.03) * key.color * cw * 1.6 / max(alpha, 0.12);
    }
#endif
    alpha = saturate(max(alpha, vanillaFog));
    alpha = min(alpha, 0.965);
    return float4(lit / L_SCENE_K, alpha);
}

[RootSignature(RC_ROOTSIG)]
float4 TerrainTranslucentPS(VSOut i) : SV_Target0 { return WaterColor(i); }

[RootSignature(RC_ROOTSIG)]
float4 TerrainTranslucentGammaPS(VSOut i) : SV_Target0 {
    float4 c = WaterColor(i);
    return float4(LLinearToSrgb(c.rgb), c.a);
}
