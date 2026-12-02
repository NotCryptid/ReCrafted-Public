// LuminaRT clouds: ray-marched volumetric layer with sun self-shadowing, silver lining, sunset tint and aerial fade.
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

float CloudDensity(float3 pos, float bottom, float thickness, float drift, float thr, out float hNorm) {
    hNorm = saturate((pos.y - bottom) / thickness);
    float2 uv = (pos.xz + float2(drift, drift * 0.35)) * 0.0042;
    float cover = FBM(uv * 0.55 + 7.0);
    float shape = FBM(uv + float2(hNorm * 0.35, 0.0));
    float n = lerp(shape, cover, 0.35);
    float profile = smoothstep(0.0, 0.18, hNorm) * smoothstep(1.0, 0.55, hNorm);
    return saturate((n - thr) * 3.4) * profile;
}

[RootSignature(RC_ROOTSIG)]
CloudOut CloudsPS(VSOut i) {
    float tanHalfFov = g_cloud.camForward.w;
    ConstantBuffer<FrameConstants> frame = ResourceDescriptorHeap[g_cloud.frameIdx];
    float3 vv = float3(i.ndc.x * g_cloud.camRight.w * tanHalfFov, i.ndc.y * tanHalfFov, -1.0);
    float3 wv = float3(dot(frame.distortInv0.xyz, vv), dot(frame.distortInv1.xyz, vv), dot(frame.distortInv2.xyz, vv));
    float3 dir = normalize(g_cloud.camRight.xyz * wv.x + g_cloud.camUp.xyz * wv.y - g_cloud.camForward.xyz * wv.z);

    float3 o = g_cloud.origin.xyz;
    float bottom = g_cloud.layer.x;
    float thickness = max(g_cloud.layer.y * 5.0, 26.0);
    float top = bottom + thickness;
    float range = max(g_cloud.layer.z, 900.0);

    if (abs(dir.y) < 1e-4) discard;
    float ta = (bottom - o.y) / dir.y;
    float tb = (top - o.y) / dir.y;
    float t0 = max(0.0, min(ta, tb));
    float t1 = min(range, max(ta, tb));
    if (t0 >= t1) discard;

#if VOLUMETRIC_CLOUDS
    int steps = clamp(int(CLOUD_STEPS), 4, 24);
#else
    int steps = 5;
#endif
    float dt = (t1 - t0) / float(steps);
    LLight key = LKeyLight(frame);
    float3 sunDir = key.dir;
    float cosTheta = dot(dir, sunDir);
    float phase = lerp(HG(cosTheta, 0.62), HG(cosTheta, -0.25), 0.3) * 4.0 * L_PI * 0.22;

    float rainL = LRainLevel(frame);
    float thr = 0.40 - rainL * 0.16;   // storms: denser, more extensive cloud deck
    float2 pix = i.pos.xy;
    float jitter = LIGN(pix, frame.prevCamDelta.w);
    float transmittance = 1.0;
    float3 accum = 0.0;
    float firstHitT = -1.0;
    float timeDrift = frame.fog.z * 1.1;

    float3 sunLight = key.color;
    float3 ambTop = LSky(float3(0, 1, 0), frame, 5, 2) * 1.6;
    float3 ambBottom = LSky(normalize(float3(dir.x, 0.15, dir.z)), frame, 5, 2) * 0.7 + 0.02;

    [loop]
    for (int s = 0; s < steps; s++) {
        float t = t0 + (float(s) + jitter) * dt;
        float3 pos = o + dir * t;
        float hNorm;
        float density = CloudDensity(pos, bottom, thickness, timeDrift, thr, hNorm);
        if (density > 0.012) {
            if (firstHitT < 0.0) firstHitT = t;
            // Self-shadowing: march toward the light
            float od = 0.0;
            [unroll]
            for (int k = 1; k <= 3; k++) {
                float3 lp = pos + sunDir * (float(k) * 6.0);
                float hh;
                od += CloudDensity(lp, bottom, thickness, timeDrift, thr, hh) * 6.0;
            }
            float beer = exp(-od * 0.11);
            float powder = 1.0 - exp(-density * 4.0);
            float sunTerm = beer * lerp(1.0, powder, 0.55) * lerp(1.0, 0.28, rainL);
            float3 col = sunLight * sunTerm * (0.35 + phase)
                       + lerp(ambBottom, ambTop, hNorm) * (0.55 + 0.45 * beer) * lerp(1.0, 0.55, rainL);
            float stepOD = density * dt * 0.095;
            float stepAlpha = 1.0 - exp(-stepOD);
            accum += transmittance * col * stepAlpha;
            transmittance *= 1.0 - stepAlpha;
            if (transmittance < 0.03) break;
        }
    }

    float alpha = (1.0 - transmittance) * g_cloud.cloudAlpha;
    if (firstHitT < 0.0 || alpha < 0.004) discard;
    // atmospheric perspective: distant clouds melt into the sky
    float3 col = accum / max(1.0 - transmittance, 1e-3);
    col = LApplyFog(col, firstHitT, dir, frame, 0.0);
    float fadeFar = 1.0 - smoothstep(0.55, 1.0, firstHitT / range);
    alpha = min(alpha * fadeFar, 0.95);

    CloudOut r;
    r.color = float4(col * float3(g_cloud.tintR, g_cloud.tintG, g_cloud.tintB) / L_SCENE_K, alpha);
    float3 pv = dir * firstHitT;
    float3 pview = float3(dot(pv, g_cloud.camRight.xyz), dot(pv, g_cloud.camUp.xyz), -dot(pv, g_cloud.camForward.xyz));
    float viewDepth = max(-dot(frame.distortRow2.xyz, pview), 1e-4);
    r.depth = saturate(g_cloud.camUp.w / viewDepth);
    return r;
}
