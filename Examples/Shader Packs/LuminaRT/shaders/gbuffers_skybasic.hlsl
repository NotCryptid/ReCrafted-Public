// LuminaRT sky: single-scattering atmosphere, sun/moon, stars; the End: a ringed giant seen from its ring plane, and a black hole (lib/endsky.hlsli).
#include "pack_config.hlsli"
#include "rootsig.hlsli"
#include "frame.hlsli"
#include "lib/lumina.hlsli"

struct SkyRoot {
    float4 camForward;
    float4 camRight;
    float4 camUp;
    float4 params;
    uint   cloudsTex;
    uint   sunTex;
    uint   moonTex;
    uint   starTex;
    uint   frameIdx;
    uint   pad0, pad1, pad2;
};
ConstantBuffer<SkyRoot> g_sky : register(b0);

struct VSOut {
    float4 pos : SV_Position;
    float2 ndc : TEXCOORD0;
};

float3 SRGBToLinear(float3 c) { return pow(max(c, 0.0), 2.2); }
float3 LinearToSRGB(float3 c) { return pow(max(c, 0.0), 1.0 / 2.2); }

[RootSignature(RC_ROOTSIG)]
VSOut SkyVS(uint vid : SV_VertexID) {
    float2 uv = float2((vid << 1) & 2, vid & 2);
    VSOut o;
    float2 ndc = uv * float2(2.0, -2.0) + float2(-1.0, 1.0);
    o.pos = float4(ndc, 0.0, 1.0);
    o.ndc = ndc;
    return o;
}

float StarCover(Texture2DArray<float4> tex, float3 d) {
    float3 a = abs(d);
    float face, sc, tc, ma;
    if (a.x >= a.y && a.x >= a.z) { face = d.x > 0 ? 0 : 1; sc = d.x > 0 ? -d.z : d.z; tc = -d.y; ma = a.x; }
    else if (a.y >= a.z)         { face = d.y > 0 ? 2 : 3; sc = d.x; tc = d.y > 0 ? d.z : -d.z; ma = a.y; }
    else                         { face = d.z > 0 ? 4 : 5; sc = d.z > 0 ? d.x : -d.x; tc = -d.y; ma = a.z; }
    float2 uv = float2(0.5 * (sc / ma + 1.0), 0.5 * (tc / ma + 1.0));
    return tex.SampleLevel(g_pointWrap, float3(uv, face), 0.0).r;
}

bool CelestialLocal(float3 dir, float3 c, float halfSize, out float2 l) {
    l = 0;
    float k = dot(dir, c);
    if (k < 0.2) return false;
    float3 rel = dir * (100.0 / k) - c * 100.0;
    float3 tangent = float3(-c.y, c.x, 0.0);
    l = float2(rel.z, dot(rel, tangent)) / halfSize;
    return abs(l.x) < 1.0 && abs(l.y) < 1.0;
}

[RootSignature(RC_ROOTSIG)]
float4 SkyPS(VSOut i) : SV_Target0 {
    ConstantBuffer<FrameConstants> frame = ResourceDescriptorHeap[g_sky.frameIdx];
    float3 dir = LViewDir(frame, i.ndc);
    float rain = frame.sun.w;
    uint dim = LDimension(frame);

    float3 sky;
    if (dim == 2u) {
        sky = LEndSky(dir, true, frame.fog.z, length(fwidth(LViewDir(frame, i.ndc))) * 0.7);
        // the scene target is 8-bit sRGB: dither by half a step so the planet's soft terminator does not band (pure black stays black)
        float3 enc = LLinearToSrgb(sky / L_SCENE_K) + (LIGN(i.pos.xy, 0.0) - 0.5) / 255.0;
        enc = select(enc <= 0.04045, enc / 12.92, pow(max((enc + 0.055) / 1.055, 0.0), 2.4));
        return float4(enc, L_SCENE_A);
    }
    if (dim == 1u) {
        return float4(LNetherSky(dir, frame) / L_SCENE_K, L_SCENE_A);
    }

    float3 sunDir = normalize(frame.sun.xyz);
    float3 moonDir = normalize(frame.moon.xyz);
    sky = LSky(dir, frame, 9, 4);   // clamped to the horizon below it, so the distance fog melts into it

    if (dir.y < 0.0) {
        // envFog.z: 1 = the camera is above the horizon height (every normal view), 2 = it is under the world
        if (frame.envFog.z > 1.5) sky = lerp(sky, 0.0, saturate(-dir.y * 4.0));
        else sky *= lerp(1.0, 0.55, saturate(-dir.y * 2.0));
    }

    // Stars fade out with daylight and behind the horizon
    float starB = frame.starRow0.w;
    if (starB > 0.0 && g_sky.starTex != 0) {
        Texture2DArray<float4> stars = ResourceDescriptorHeap[g_sky.starTex];
        float3 sd = float3(dot(frame.starRow0.xyz, dir), dot(frame.starRow1.xyz, dir), dot(frame.starRow2.xyz, dir));
        float cover = StarCover(stars, sd);
        sky += (starB * starB * 3.0) * cover * float3(0.85, 0.92, 1.0) * rain * saturate(dir.y * 8.0 + 0.3);
    }

    // Sun: round disc with a hot core, limb-darkened and tinted by the atmosphere it shines through
    float sunCos = dot(dir, sunDir);
    float3 sunCol = LSunTransmittance(sunDir.y, LAerosol(float(ATMOSPHERE_HAZE))) * smoothstep(-0.06, 0.02, sunDir.y);
    float disc = smoothstep(0.99996 - 0.00006, 0.99996 + 0.00003, sunCos);
    float glare = pow(saturate(sunCos), 900.0) * 0.5 + pow(saturate(sunCos), 90.0) * 0.12;
    sky += sunCol * (disc * 60.0 + glare * 6.0) * rain;

    // Moon sprite
    float2 l;
    if (g_sky.moonTex != 0 && CelestialLocal(dir, moonDir, 20.0, l)) {
        Texture2DArray<float4> moonT = ResourceDescriptorHeap[g_sky.moonTex];
        float4 m = moonT.SampleLevel(g_pointWrap, float3((1.0 - l) * 0.5, frame.moon.w), 0.0);
        sky += m.rgb * m.a * 1.6 * rain * (1.0 - smoothstep(0.52, 0.62, length(l)));
    }

    return float4(sky / L_SCENE_K, L_SCENE_A);
}
