// LuminaRT clouds: ray-marched volumetric cumulus (3D billowy base eroded by fine detail), multi-octave scattering with powder and
// silver lining, warm sunset undersides, a high cirrus sheet, aerial perspective, and storm/rain response.
#include "pack_config.hlsli"
#include "rootsig.hlsli"
#include "frame.hlsli"
#include "lib/lumina.hlsli"

struct CloudRoot {
    float4 camForward;
    float4 camRight;
    float4 camUp;
    float4 origin;
    float4 layer;
    uint   cloudsTex;
    float  tintR, tintG, tintB;
    float  cloudAlpha;
    uint   frameIdx;
};
ConstantBuffer<CloudRoot> g_cloud : register(b0);

struct VSOut {
    float4 pos : SV_Position;
    float2 ndc : TEXCOORD0;
};

struct CloudOut {
    float4 color : SV_Target0;
    float  depth : SV_Depth;
};

[RootSignature(RC_ROOTSIG)]
VSOut CloudsVS(uint vid : SV_VertexID) {
    float2 uv = float2((vid << 1) & 2, vid & 2);
    VSOut o;
    float2 ndc = uv * float2(2.0, -2.0) + float2(-1.0, 1.0);
    o.pos = float4(ndc, 0.0, 1.0);
    o.ndc = ndc;
    return o;
}

float Hash21(float2 p) { return LHash21(p); }

float Noise2D(float2 p) {
    float2 i = floor(p);
    float2 f = frac(p);
    f = f * f * (3.0 - 2.0 * f);
    float a = Hash21(i);
    float b = Hash21(i + float2(1.0, 0.0));
    float c = Hash21(i + float2(0.0, 1.0));
    float d = Hash21(i + float2(1.0, 1.0));
    return lerp(lerp(a, b, f.x), lerp(c, d, f.x), f.y);
}

float FBM(float2 p) {
    float v = 0.0, a = 0.5;
    for (int i = 0; i < 4; i++) {
        v += a * Noise2D(p);
        p *= 2.05;
        a *= 0.5;
    }
    return v;
}

float HG(float c, float g) {
    float g2 = g * g;
    return (1.0 - g2) / (4.0 * L_PI * pow(1.0 + g2 - 2.0 * g * c, 1.5));
}

#ifndef CLOUD_QUALITY
#define CLOUD_QUALITY 2
#endif

/// Cumulus density: coverage mask x billowy 3D base, eroded by finer 3D detail near the edges.
float CloudShape(float3 pos, float bottom, float thickness, float t, float thr, float detail, out float hN) {
    hN = saturate((pos.y - bottom) / thickness);
    float3 p = float3(pos.x + t * 1.4, pos.y, pos.z + t * 0.5);
    // Isotropic coordinates so clouds are crisp, natural puffs instead of stretched low-res bands.
    float cover = FBM(float2(p.x * 0.0014, p.z * 0.0014) + 3.0);
    float3 q = float3(p.x * 0.0036, p.y * 0.0068 + t * 0.002, p.z * 0.0036);
    float base = LNoise3(q) * 0.56 + LNoise3(q * 2.4 + 5.0) * 0.28 + LNoise3(q * 5.2 + 11.0) * 0.16;
    // Fewer, well-separated billowing cumulus puffs with wide open sky between them
    float top = lerp(0.55, 0.96, saturate(cover * 1.7 - 0.22));
    float profile = smoothstep(0.0, 0.08, hN) * smoothstep(top, top * 0.42, hN);
    float d = lerp(base, cover, 0.42) - (thr + 0.08);
    if (d > -0.02 && detail > 0.01) {
        float3 e = p * 0.046 + float3(0.0, t * 0.01, 0.0);
        float er = LNoise3(e) * 0.52 + LNoise3(e * 2.6 + 3.0) * 0.30 + LNoise3(e * 5.8) * 0.18;
        d -= er * 0.28 * detail * (1.0 - 0.45 * hN) * saturate(1.0 - d * 3.0);
    }
    float dens = saturate(d * 2.8);
    return dens * dens * (3.0 - 2.0 * dens) * profile;   // smooth shoulder: no hard cut-out edge for the march to stair-step on
}

[RootSignature(RC_ROOTSIG)]
CloudOut CloudsPS(VSOut i) {
    float tanHalfFov = g_cloud.camForward.w;
    ConstantBuffer<FrameConstants> frame = ResourceDescriptorHeap[g_cloud.frameIdx];
    float3 dir = LViewDir(frame, i.ndc);

    float3 o = g_cloud.origin.xyz;
    float rainL = LRainLevel(frame);
    float bottom = g_cloud.layer.x;
    float thunder = frame.weatherB.y;
    float thickness = max(g_cloud.layer.y * 30.0, 190.0) * lerp(1.0, 1.9, rainL) * (1.0 + 0.45 * thunder);
    float top = bottom + thickness;
    float range = max(g_cloud.layer.z, 1400.0);

    if (abs(dir.y) < 1e-4) discard;
    float ta = (bottom - o.y) / dir.y;
    float tb = (top - o.y) / dir.y;
    float t0 = max(0.0, min(ta, tb));
    float t1 = min(range, max(ta, tb));
    bool slab = t0 < t1;

#if VOLUMETRIC_CLOUDS
    int baseSteps = (CLOUD_QUALITY <= 1) ? 10 : (CLOUD_QUALITY == 2 ? 14 : 22);
    int maxSteps = (CLOUD_QUALITY <= 1) ? 20 : (CLOUD_QUALITY == 2 ? 28 : 44);
    int lsteps = (CLOUD_QUALITY <= 2) ? 2 : 3;
    bool detailOn = CLOUD_QUALITY >= 2;
#else
    int baseSteps = 8; int maxSteps = 12; int lsteps = 2; bool detailOn = false;
#endif
    // Rays that skim the deck cross hundreds of blocks of it: step count follows the slab length (a step never spans more than ~a third of
    // the deck's thickness), otherwise those rays undersample and the cloud edges stair-step and speckle.
    int steps = clamp(int(ceil((t1 - t0) / (thickness * 0.32))), baseSteps, maxSteps);
    LLight key = LKeyLight(frame);
    float3 sunDir = key.dir;
    float cosTheta = dot(dir, sunDir);
    float time = frame.fog.z;
    float thr = 0.50 - rainL * 0.15 - thunder * 0.07;     // storms: much denser cover, thunderheads denser still

#if RC_DLSS_RR
    float jitter = LIGN(i.pos.xy, frame.prevCamDelta.w);
#else
    float jitter = LIGN(i.pos.xy, 0.0);
#endif
    float transmittance = 1.0;
    float3 accum = 0.0;
    float firstHitT = -1.0;
    float hitW = 0.0, hitT = 0.0;

    float3 sunCol = key.color;
    float3 skyTop = LSky(float3(0, 1, 0), frame, 4, 2) * 1.5;
    float3 glowDir = normalize(float3(sunDir.x, 0.10, sunDir.z) + float3(1e-4, 0, 0));
    float3 warmUnder = LSky(glowDir, frame, 5, 2) * 1.5;           // sunrise/sunset light bouncing under the deck
    float sunLow = saturate(1.0 - sunDir.y * 3.2);
    float3 pinkTint = lerp(float3(1.0, 1.0, 1.0), float3(1.0, 0.58, 0.42), sunLow);   // vivid peach/gold rims at sunset
    float flash = frame.weatherC.w;
    float3 flashPos = g_cloud.origin.xyz + float3(frame.weatherC.x, 0.0, frame.weatherC.z);
    flashPos.y = bottom + thickness * 0.45;

    if (slab) {
        float dt = (t1 - t0) / float(steps);
        [loop]
        for (int s = 0; s < steps; s++) {
            float t = t0 + (float(s) + jitter) * dt;
            float3 pos = o + dir * t;
            float hN;
            float detailW = detailOn ? 1.0 - smoothstep(380.0, 900.0, t) : 0.0;   // fine erosion would only alias in the distance
            float density = CloudShape(pos, bottom, thickness, time, thr, detailW, hN);
            if (density > 0.012) {
                // optical depth toward the light, geometric step sizes
                float od = 0.0;
                float lstep = thickness * 0.14;
                [unroll]
                for (int k = 1; k <= 3; k++) {
                    if (k > lsteps) break;
                    float hh;
                    float3 lp = pos + sunDir * (lstep * float(k) * float(k) * 0.6);
                    od += CloudShape(lp, bottom, thickness, time, thr, 0.0, hh) * lstep * float(k) * 0.9;
                }
                // multi-scatter approximation: successive octaves scatter less light, absorb less and lose their phase focus
                float sunTerm = 0.0;
                float a = 1.0, b = 1.0, c = 1.0;
                [unroll]
                for (int m = 0; m < 3; m++) {
                    float ph = lerp(HG(cosTheta, 0.62 * c), HG(cosTheta, -0.30 * c), 0.22) * 4.0 * L_PI * 0.14;
                    sunTerm += a * exp(-od * 0.115 * b) * (0.22 + ph);
                    a *= 0.5; b *= 0.5; c *= 0.5;
                }
                float powder = 1.0 - exp(-density * 5.0);
                sunTerm *= lerp(1.0, powder * 1.6, 0.5);
                float rim = pow(saturate(cosTheta), 10.0) * (1.0 - saturate(od * 0.22)) * 2.2;   // crisp silver / gold lining
                float3 col = sunCol * 1.65 * (sunTerm + rim * pinkTint) * lerp(1.0, 0.22, rainL)
                           + lerp(warmUnder * 0.24 * pinkTint + skyTop * 0.08, skyTop * 0.52 + warmUnder * 0.16, saturate(hN * 1.45)) * (0.30 + 0.70 * exp(-od * 0.07)) * lerp(1.0, 0.45, rainL) * lerp(1.0, 0.6, thunder)
                           + sunCol * 0.10 * sunLow * (1.0 - hN);
                if (flash > 0.01) col += float3(0.70, 0.80, 1.0) * flash * 7.0 * exp(-length(pos - flashPos) / 320.0) * (0.35 + 0.65 * saturate(density * 3.0));   // lightning inside the cloud
                float stepAlpha = 1.0 - exp(-density * dt * 0.05);
                accum += transmittance * col * stepAlpha;
                float wHit = transmittance * stepAlpha;   // depth = opacity-weighted mean distance: steady, unlike the first sample that crosses a threshold
                hitW += wHit; hitT += wHit * t;
                transmittance *= 1.0 - stepAlpha;
                if (transmittance < 0.03) break;
            }
        }
    }

    if (hitW > 1e-4) firstHitT = hitT / hitW;

    // High cirrus / altocumulus sheet: stretched streaks lit from beneath, behind the cumulus deck
    float cirrusAlpha = 0.0;
    float cirrusT = -1.0;
    {
        float planeY = bottom + 430.0;
        float tc = (planeY - o.y) / dir.y;
        if (tc > 0.0 && tc < range * 2.0) {
            float3 cp = o + dir * tc;
            float2 uv = float2(cp.x + time * 3.0, cp.z + time * 1.0) * float2(0.0011, 0.0034);
            float n = FBM(uv * 1.6) * 0.7 + FBM(uv * 5.0 + 9.0) * 0.3;
            float d = saturate((n - lerp(0.52, 0.38, rainL)) * 3.0);
            float edge = smoothstep(0.0, 0.25, dir.y);
            cirrusAlpha = d * lerp(0.45, 0.20, 1.0 - rainL) * edge * (1.0 - smoothstep(0.7, 1.0, tc / (range * 2.0)));
            cirrusT = tc;
        }
    }
    if (cirrusAlpha > 0.003) {
        float3 ccol = sunCol * (0.55 + 0.9 * pow(saturate(cosTheta * 0.5 + 0.5), 4.0)) * lerp(1.0, 0.3, rainL)
                    + warmUnder * 0.55 + skyTop * 0.25;
        accum += transmittance * ccol * cirrusAlpha;
        transmittance *= 1.0 - cirrusAlpha;
        if (firstHitT < 0.0) firstHitT = cirrusT;
    }

    float alpha = (1.0 - transmittance) * g_cloud.cloudAlpha;
    if (firstHitT < 0.0 || alpha < 0.004) discard;
    float3 col = accum / max(1.0 - transmittance, 1e-3);
    col = LApplyFog(col, firstHitT * 0.45, dir, frame, 0.0);   // gentler than terrain so the horizon banks stay readable
    float fadeFar = 1.0 - smoothstep(0.7, 1.0, firstHitT / range);
    alpha = min(alpha * fadeFar, 0.95);

    CloudOut r;
    r.color = float4(col * float3(g_cloud.tintR, g_cloud.tintG, g_cloud.tintB) / L_SCENE_K, alpha);
    float3 pv = dir * firstHitT;
    float3 pview = float3(dot(pv, g_cloud.camRight.xyz), dot(pv, g_cloud.camUp.xyz), -dot(pv, g_cloud.camForward.xyz));
    float viewDepth = max(-dot(frame.distortRow2.xyz, pview), 1e-4);
    r.depth = saturate(g_cloud.camUp.w / viewDepth);
    return r;
}
