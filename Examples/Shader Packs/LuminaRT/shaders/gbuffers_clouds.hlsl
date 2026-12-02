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

float Hash21(float2 p) {
    p = frac(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return frac(p.x * p.y);
}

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
float CloudShape(float3 pos, float bottom, float thickness, float t, float thr, bool detail, out float hN) {
    hN = saturate((pos.y - bottom) / thickness);
    float3 p = float3(pos.x + t * 1.4, pos.y, pos.z + t * 0.5);
    float cover = FBM(p.xz * 0.0014 + 3.0);
    float3 q = float3(p.x * 0.0036, p.y * 0.0075 + t * 0.003, p.z * 0.0036);
    float base = LNoise3(q) * 0.58 + LNoise3(q * 2.3 + 5.0) * 0.28 + LNoise3(q * 5.1 + 11.0) * 0.14;
    // taller puffs where the coverage mask is strong, flat bellies everywhere
    float top = lerp(0.55, 1.0, saturate(cover * 1.6 - 0.2));
    float profile = smoothstep(0.0, 0.10, hN) * smoothstep(top, top * 0.45, hN);
    float d = lerp(base, cover, 0.40) - thr;
    if (d > -0.02 && detail) {
        float3 e = p * 0.030 + float3(0.0, t * 0.01, 0.0);
        float er = LNoise3(e) * 0.55 + LNoise3(e * 2.7 + 3.0) * 0.30 + LNoise3(e * 6.3) * 0.15;
        d -= er * 0.34 * (1.0 - 0.5 * hN) * saturate(1.0 - d * 3.0);
    }
    return saturate(d * 3.4) * profile;
}

[RootSignature(RC_ROOTSIG)]
CloudOut CloudsPS(VSOut i) {
    float tanHalfFov = g_cloud.camForward.w;
    ConstantBuffer<FrameConstants> frame = ResourceDescriptorHeap[g_cloud.frameIdx];
    float3 vv = float3(i.ndc.x * g_cloud.camRight.w * tanHalfFov, i.ndc.y * tanHalfFov, -1.0);
    float3 wv = float3(dot(frame.distortInv0.xyz, vv), dot(frame.distortInv1.xyz, vv), dot(frame.distortInv2.xyz, vv));
    float3 dir = normalize(g_cloud.camRight.xyz * wv.x + g_cloud.camUp.xyz * wv.y - g_cloud.camForward.xyz * wv.z);

    float3 o = g_cloud.origin.xyz;
    float rainL = LRainLevel(frame);
    float bottom = g_cloud.layer.x;
    float thickness = max(g_cloud.layer.y * 22.0, 130.0) * lerp(1.0, 1.9, rainL);
    float top = bottom + thickness;
    float range = max(g_cloud.layer.z, 1400.0);

    if (abs(dir.y) < 1e-4) discard;
    float ta = (bottom - o.y) / dir.y;
    float tb = (top - o.y) / dir.y;
    float t0 = max(0.0, min(ta, tb));
    float t1 = min(range, max(ta, tb));
    bool slab = t0 < t1;

#if VOLUMETRIC_CLOUDS
    int steps = (CLOUD_QUALITY <= 1) ? 10 : (CLOUD_QUALITY == 2 ? 22 : 30);
    int lsteps = (CLOUD_QUALITY <= 1) ? 2 : 3;
    bool detail = CLOUD_QUALITY >= 2;
#else
    int steps = 6; int lsteps = 2; bool detail = false;
#endif
    LLight key = LKeyLight(frame);
    float3 sunDir = key.dir;
    float cosTheta = dot(dir, sunDir);
    float time = frame.fog.z;
    float thr = 0.43 - rainL * 0.17;     // storms: much denser cover

    float jitter = LIGN(i.pos.xy, 0.0);   // stable pattern: cloud pixels are blended in-engine, so frame-varying jitter would flicker
    float transmittance = 1.0;
    float3 accum = 0.0;
    float firstHitT = -1.0;

    float3 sunCol = key.color;
    float3 skyTop = LSky(float3(0, 1, 0), frame, 5, 2) * 1.5;
    float3 glowDir = normalize(float3(sunDir.x, 0.10, sunDir.z) + float3(1e-4, 0, 0));
    float3 warmUnder = LSky(glowDir, frame, 6, 3) * 0.9;           // sunrise/sunset light bouncing under the deck
    float sunLow = saturate(1.0 - sunDir.y * 3.0);

    if (slab) {
        float dt = (t1 - t0) / float(steps);
        [loop]
        for (int s = 0; s < steps; s++) {
            float t = t0 + (float(s) + jitter) * dt;
            float3 pos = o + dir * t;
            float hN;
            float density = CloudShape(pos, bottom, thickness, time, thr, detail, hN);
            if (density > 0.012) {
                if (firstHitT < 0.0) firstHitT = t;
                // optical depth toward the light, geometric step sizes
                float od = 0.0;
                float lstep = thickness * 0.14;
                [unroll]
                for (int k = 1; k <= 3; k++) {
                    if (k > lsteps) break;
                    float hh;
                    float3 lp = pos + sunDir * (lstep * float(k) * float(k) * 0.6);
                    od += CloudShape(lp, bottom, thickness, time, thr, false, hh) * lstep * float(k) * 0.9;
                }
                // multi-scatter approximation: successive octaves scatter less light, absorb less and lose their phase focus
                float sunTerm = 0.0;
                float a = 1.0, b = 1.0, c = 1.0;
                [unroll]
                for (int m = 0; m < 3; m++) {
                    float ph = lerp(HG(cosTheta, 0.80 * c), HG(cosTheta, -0.30 * c), 0.22) * 4.0 * L_PI * 0.14;
                    sunTerm += a * exp(-od * 0.115 * b) * (0.28 + ph);
                    a *= 0.5; b *= 0.5; c *= 0.5;
                }
                float powder = 1.0 - exp(-density * 5.0);
                sunTerm *= lerp(1.0, powder * 1.6, 0.5);
                float rim = pow(saturate(cosTheta), 8.0) * (1.0 - saturate(od * 0.25)) * 2.5;   // silver lining
                float3 col = sunCol * (sunTerm + rim) * lerp(1.0, 0.22, rainL)
                           + lerp(warmUnder, skyTop, saturate(hN * 1.3)) * (0.55 + 0.4 * exp(-od * 0.05)) * lerp(1.0, 0.45, rainL)
                           + sunCol * 0.05 * sunLow * (1.0 - hN);
                float stepAlpha = 1.0 - exp(-density * dt * 0.05);
                accum += transmittance * col * stepAlpha;
                transmittance *= 1.0 - stepAlpha;
                if (transmittance < 0.03) break;
            }
        }
    }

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
            cirrusAlpha = d * 0.55 * edge * (1.0 - smoothstep(0.7, 1.0, tc / (range * 2.0)));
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
