// LuminaRT water: procedural ripples, Fresnel sky + ray-traced reflections, sun glitter, sky-tinted body colour and aerial perspective.
#include "pack_config.hlsli"
#include "common.hlsli"
#include "lib/lumina.hlsli"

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
        float rn = LRainLevel(frame) * smoothstep(0.86, 0.97, i.light.x);
        if (rn > 0.02 && abs(n.y) < 0.5) {
            float4 dr = LRainDrips(i.worldPos, n, frame.fog.z);
            dripM = dr.w * rn;
            // beads refract what is behind them: darker, slightly brighter rim from the sky
            lit = lerp(lit, lit * 0.5 + env * 0.45 + 0.04, dripM);
        }
    }
#endif
    float alpha = min(max(max(c.a, fr * 0.9), dripM * 0.9), 0.965);
    return float4(lit / L_SCENE_K, alpha);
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

    uint mat = LMaterial(frame, uint(i.uvw.z + 0.5));
    if (mat != MAT_WATER) return GlassColor(i, c, frame, key, V, skyVis);

    // Calm ponds: four horizontal rays from the surface; a shore within a few blocks on most sides means a small, sheltered pool
    float calm = 0.0;
    if (topFace && LRTReady(frame) && dist < 70.0) {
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
        float fade = 1.0 - smoothstep(40.0, 150.0, dist);   // far ripples would only alias
        sl *= amp * fade * lerp(1.0, 0.10, calm);
        float rainL = LRainLevel(frame);
        rainL *= smoothstep(0.86, 0.97, i.light.x);
        if (rainL > 0.02) sl += LRainRipple(i.worldPos.xz, t) * rainL * 1.1 * lerp(1.0, 0.0, smoothstep(30.0, 90.0, dist));
        n = normalize(float3(-sl.x, 1.0, -sl.y));
        roughSlope = length(sl);
    }
#endif

    // Depth below the surface (ray-traced when available): drives absorption tint, shoreline fade and foam
    float depthBelow = 8.0;
    float3 floorAlb = 0.0;
    bool sawFloor = false;
#if RT_REFLECTIONS
    if (topFace && LRTReady(frame) && dist < 80.0) {
        float3 rd = refract(-V, n, 0.75);
        rd.y = min(rd.y, -0.08);
        rd = normalize(rd);
        float3 o = i.relPos - float3(0.0, 0.12, 0.0);
        float acc = 0.0;
        [loop]
        for (int k = 0; k < 3; k++) {
            LRTHit h = LTraceClosest(frame, o, rd, 24.0, g_root.blockTextures);
            if (!h.hit) break;
            if (LMaterial(frame, h.layer) == MAT_WATER) { o += rd * (h.t + 0.02); acc += h.t + 0.02; continue; }
            depthBelow = (acc + h.t) * (-rd.y) + 0.12;   // vertical depth
            floorAlb = h.albedo;
            sawFloor = true;
            break;
        }
    }
#endif

    float ringGlow = 0.0;
    if (topFace) {
        float2 absXZ = float2(frame.cameraBlock.x, frame.cameraBlock.z) + frame.cameraFrac.xz + i.relPos.xz;
        float2 es = LWaterEvents(frame, absXZ, t);
        n = normalize(n + float3(-es.x, 0.0, -es.y));
        roughSlope += length(es) * 0.6;
        ringGlow = saturate(length(es) * 1.6);
    }

    float ndv = saturate(dot(n, V));
    float fresnel = 0.02 + 0.98 * pow(1.0 - ndv, 5.0);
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

    // Body colour: biome tint, light absorbed with depth (red first), the lit floor shows through shallows
    float3 amb = LAmbient(float3(0, 1, 0), frame, key);
    float3 tintC = c.rgb;
    float3 skyIn = amb * lerp(0.15, 1.0, skyVis) + key.color * 0.3 * saturate(key.dir.y) * skyVis;
    float3 absorb = exp(-depthBelow * float3(0.55, 0.17, 0.10));
    float3 deepCol = tintC * float3(0.20, 0.55, 0.70) * skyIn * 0.35 + tintC * 0.006;
    float3 floorLit = floorAlb * skyIn * 0.9 * absorb;
    float3 body = lerp(deepCol, floorLit + deepCol * (1.0 - absorb) * 0.7, sawFloor ? saturate(absorb.g * 1.1) : 0.0);

    float reflGlow = ringGlow;
    float reflW = lerp(fresnel, 1.0, 0.0) * lerp(0.35, 1.0, skyVis);
    float3 lit = lerp(body, refl, saturate(reflW)) + glitter;
    lit += (env * 0.35 + key.color * 0.06 * skyVis + 0.015) * reflGlow;   // ripple crests catch the sky

    float vanillaFog = LVanillaFog(dist, frame);
    if (frame.settings.z > 0.5 || frame.fogColor.w > 0.5)
        lit = LApplyFog(lit, dist, normalize(i.relPos), frame, vanillaFog);

    float shallow = sawFloor ? smoothstep(0.0, 2.2, depthBelow) : 1.0;
    float foam = sawFloor ? smoothstep(0.55, 0.05, depthBelow) * (0.55 + 0.45 * LNoise3(float3(i.worldPos.xz * 2.6, t * 0.6))) : 0.0;
    lit = lerp(lit, (float3(0.9, 0.93, 0.95) * skyIn * 1.4 + key.color * 0.5 * skyVis) * 0.9, saturate(foam) * 0.65);
    float alpha = lerp(c.a * 0.82, 0.97, saturate(fresnel * 1.4));
    alpha = lerp(alpha * 0.40, alpha, shallow);
    alpha = max(alpha, saturate(foam) * 0.85);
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
