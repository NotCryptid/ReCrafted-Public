// LuminaRT terrain: key light with inline-DXR soft shadows + contact AO, sky-tinted ambient, GGX/sky-reflection specular, aerial perspective.
#include "pack_config.hlsli"
#include "common.hlsli"
#include "lib/lumina.hlsli"
#include "shaderpack_guides.hlsli"   // Ray Reconstruction guide targets (RC_DLSS_RR)

struct TerrainOut {
    float4 color : SV_Target0;
    RC_GUIDE_TARGETS
};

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

static const float kFaceShade[6]       = { 0.50, 1.00, 0.80, 0.80, 0.60, 0.60 };
static const float kFaceShadeSmooth[6] = { 0.54, 1.00, 0.83, 0.83, 0.66, 0.66 };

float3 SRGBToLinear(float3 c) { return pow(max(c, 0.0), 2.2); }
int SignExtend7(uint v) { return (v & 64) != 0 ? int(v | 0xFFFFFF80u) : int(v & 127u); }

// ---- Mesh expansion (shaderpack.json capabilities.meshExpansion) -------------------------------------------------------------------
// The engine draws the opaque "up" bucket 10 times and the cutout bucket 4 times; SV_InstanceID 0 is the block's own face, instances 1...
// are free to grow extra geometry from the same quad. Here: grass-top quads grow tapered, leaning, swaying blade cards that stand 0.4-0.9
// of a block above the block, the vanilla grass / fern cross quads (hidden at instance 0) are replaced by taller blade cards, and leaf
// quads grow small leaf cards that spill 0.1-0.5 block out of the cube. Instances that do not apply (other materials, far away, thinned
// by distance) collapse to a point outside the clip volume. Each card traces one sun-shadow ray from its own position in the vertex
// shader, so blades and leaf cards sit in the same terrain shadows as the ground, with dappled light under leaves.
#ifndef GRASS_BLADES
#define GRASS_BLADES 1
#endif
#ifndef LEAF_SPILL
#define LEAF_SPILL 1
#endif
static const uint FLAG_BLADE = 32u, FLAG_LEAFCARD = 64u, FLAG_NOTEX = 128u;
static const float kBladeCards = 9.0, kLeafCards = 3.0, kTuftCards = 3.0;

float CardSunVis(ConstantBuffer<FrameConstants> frame, float3 relPoint, float3 seed3, float dq) {
    if (!LRTReady(frame) || dq > 52.0) return 1.0;
    LLight key = LKeyLight(frame);
    if (dot(key.color, 1.0) < 0.001) return 1.0;
    float3 dir = LConeDir(key.dir, key.radius * 1.4, frac(seed3.xy * 7.13 + seed3.z * 3.7));   // fixed per card: stable, no flicker
    float3 tr = LShadowTransmit(frame, relPoint, dir, 96.0, g_root.blockTextures);
    return lerp(0.22, 1.0, LLuma(tr));
}

VSOut ExpansionVS(uint inst, SectionRecord r, ConstantBuffer<FrameConstants> frame, uint4 qa, uint4 qb, float3 base, float pw, float ph,
                  uint face, uint texture, float3 tintSRGB, uint2 c) {
    VSOut o = (VSOut)0;
    o.position = float4(2.0, 2.0, 2.0, 1.0);
    if (r.scale != 0) return o;
    uint cls = LMaterial(frame, texture);
    bool isCross = face >= 6 && face < 10;
    bool blade = GRASS_BLADES && cls == MAT_GRASS && face == 1;
    bool tuft = GRASS_BLADES && isCross && (cls == MAT_TUFT || cls == MAT_TALLGRASS);
    bool leaf = LEAF_SPILL && cls == MAT_LEAVES && face < 6;
    if (!blade && !tuft && !leaf) return o;

    float3 subOff = RCModelOffset(qa.w);
    float3 N0 = face < 6 ? float3(kNormal[face]) : float3(0, 1, 0);
    float3 au = face < 6 ? float3(kAxisU[face]) : float3(1, 0, 0);
    float3 av = face < 6 ? float3(kAxisV[face]) : float3(0, 0, 1);
    float3 fc = face < 6 ? base + subOff + au * (pw * 0.5) + av * (ph * 0.5) : base + subOff + float3(pw * 0.5, 0.0, pw * 0.5);
    float3 blockOrigin = float3(r.origin - frame.cameraBlock.xyz) - frame.cameraFrac.xyz;
    float3 wOrigin = float3(r.origin & 1023);
    float dq = length(blockOrigin + fc);
    uint j = inst - 1;
    float3 cellW = wOrigin + floor(face < 6 ? fc - N0 * 0.5 : fc + float3(0, 0.5, 0));
    float tt = frame.fog.z;
    float3 fv = N0 * 3.1 + float(face) * 0.37;
    float3 h = LHash33(cellW * 1.31 + float(j) * 5.77 + fv + 0.5);
    float3 h2 = LHash33(cellW.zxy * 0.77 + float(j) * 2.31 + fv.yzx + 17.0);
    float3 h3 = LHash33(cellW.yzx * 1.93 + float(j) * 4.19 + fv.zxy + 29.0);
    float3 pos, cardN;
    float3 sunPoint;
    uint kind;
    if (blade || tuft) {
        // distance thinning: every card has its own threshold and shrinks away as the keep fraction drops below it (no visible rings)
        float count = blade ? kBladeCards : kTuftCards;
        float keepF = 1.0 - smoothstep(blade ? 8.0 : 14.0, blade ? 34.0 : 44.0, dq);
        float vis = saturate((keepF - (float(j) + h3.z) / count) * 5.0);
        if (vis <= 0.0) return o;
        float hLo = 0.40, hHi = 0.90, cw = 0.36 + 0.22 * h.z;
        if (tuft) { hLo = cls == MAT_TALLGRASS ? 0.85 : 0.45; hHi = cls == MAT_TALLGRASS ? 1.5 : 1.0; cw = 0.46 + 0.26 * h.z; }
        float H = lerp(hLo, hHi, h2.x * 0.6 + h2.x * h2.x * 0.4) * (1.0 - smoothstep(26.0, 44.0, dq)) * vis;
        if (H < 0.06) return o;
        float3 pB = blade ? base + subOff + au * (h.x * pw) + av * (h.y * ph)
                          : base + subOff + float3(0.1 + 0.8 * h.x, 0.0, 0.1 + 0.8 * h.y);
        float ang = h2.y * 3.14159265;
        float3 right = float3(cos(ang), 0.0, sin(ang));
        float la = h2.z * 6.2831853;
        float2 lean = float2(cos(la), sin(la)) * (0.07 + 0.2 * h.z) * H;
        float2 wnd = LWind(wOrigin + pB, tt) * (0.10 * H);
        cardN = float3(-right.z, 0.0, right.x);
        bool back = dot(cardN, blockOrigin + pB + float3(0, 0.5 * H, 0)) > 0.0;
        uint2 cc = uint2(back ? 1 - c.x : c.x, c.y);
        float vy = float(cc.y);
        pos = pB + right * ((float(cc.x) - 0.5) * cw) + float3(0, vy * H - 0.03 * (1.0 - vy), 0) + float3(lean.x + wnd.x, 0.0, lean.y + wnd.y) * (vy * vy);
        sunPoint = blockOrigin + pB + float3(0, 0.5 * H, 0);
        c = cc;
        kind = FLAG_BLADE | (tuft ? FLAG_NOTEX : 0u);
    } else {
        float visL = saturate(((1.0 - smoothstep(30.0, 46.0, dq)) - (float(j) + h3.z) / kLeafCards) * 4.0);
        if (visL <= 0.0) return o;
        float3 ctr = fc + au * ((h.x - 0.5) * (pw + 0.5)) + av * ((h.y - 0.5) * (ph + 0.5)) + N0 * (0.06 + 0.28 * h.z);
        float3 rn = normalize(h2 * 2.0 - 1.0 + 1e-3);
        cardN = normalize(lerp(rn, N0, 0.2));
        float3 T, B;
        LBasis(cardN, T, B);
        float a = h3.x * 6.2831853;
        float ca = cos(a), sa = sin(a);
        float3 T2 = T * ca + B * sa, B2 = B * ca - T * sa;
        float hs = (0.27 + 0.13 * h3.y) * visL;
        // Trace the card's sun visibility from its un-swayed anchor so wind motion doesn't
        // move the ray origin across static RT leaf quads and cause shadow flickering.
        sunPoint = blockOrigin + ctr + N0 * 0.08;
        bool back = dot(cardN, blockOrigin + ctr) > 0.0;
        float2 wv = LWind(wOrigin + ctr, tt * 1.4) * 0.025;
        ctr.xz += wv;
        uint2 cc = uint2(back ? 1 - c.x : c.x, c.y);
        pos = ctr + T2 * ((float(cc.x) - 0.5) * 2.0 * hs) + B2 * ((float(cc.y) - 0.5) * 2.0 * hs);
        c = cc;
        kind = FLAG_LEAFCARD;
    }

    float sky = 0.0, blk = 0.0;
    [unroll]
    for (uint q = 0; q < 4; q++) {
        uint cv = ((q < 2 ? qb.y : qb.z) >> ((q & 1) * 12)) & 0xFFF;
        sky += float((cv >> 2) & 31) / 30.0;
        blk += float((cv >> 7) & 31) / 30.0;
    }
    float3 rel = blockOrigin + pos;
    o.position = mul(frame.viewProj, float4(rel, 1.0));
    o.uvw = float3(float(c.x), float(c.y), float(texture));
    o.shade = CardSunVis(frame, sunPoint, h, dq);      // cards carry their sun visibility here (the pixel shader does not trace for them)
    o.light = float2(sky, blk) * 0.25;
    o.dist = length(rel);
    o.tint = SRGBToLinear(tintSRGB);
    o.relPos = rel;
    o.normal = cardN;
    o.worldPos = wOrigin + pos;
    o.flags = kind | (uint(frac(h.z * 97.13 + h2.y * 31.7) * 65535.0) << 8);
    return o;
}

[RootSignature(RC_ROOTSIG)]
VSOut TerrainVS(uint vid : SV_VertexID, uint inst : SV_InstanceID) {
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

    uint corner = ((vid & 3) + flipDiag) & 3;
    uint2 c = uint2(corner == 1 || corner == 2 ? 1 : 0, corner >= 2 ? 1 : 0);
    if (inst > 0) return ExpansionVS(inst, r, frame, qa, qb, base, pw, ph, face, texture, tintSRGB, c);

    float3 local;
    float2 f;
    float shade;
    uint lightIndex;
    float3 nrm;
    float smoothMode = frame.settings.w;

    if (r.scale > 0 && face >= 10 && face < 15) {
        if (face == 10) {
            c.x = 1 - c.x;
            lightIndex = c.y == 0 ? c.x : 3 - c.x;
            float h00 = float(qb.w & 255) / 8.0, h10 = float((qb.w >> 8) & 255) / 8.0;
            float h11 = float((qb.w >> 16) & 255) / 8.0, h01 = float((qb.w >> 24) & 255) / 8.0;
            float hy = (c.y == 0) ? (c.x == 0 ? h00 : h10) : (c.x == 0 ? h01 : h11);
            local = base + float3(float(c.x) * pw, hy, float(c.y) * ph);
            nrm = normalize(float3(((h00 + h01) - (h10 + h11)) * 0.5 / max(pw, 1e-3), 1.0,
                                   ((h00 + h10) - (h01 + h11)) * 0.5 / max(ph, 1e-3)));
            float3 n2 = nrm * nrm;
            shade = n2.y + n2.x * kFaceShade[4] + n2.z * kFaceShade[2];
        } else {
            uint sideFace = face - 9;
            if (kMirrorU[sideFace] != 0) c.x = 1 - c.x;
            lightIndex = c.y == 0 ? c.x : 3 - c.x;
            float h0 = float(qb.w & 255) / 8.0, h1 = float((qb.w >> 8) & 255) / 8.0;
            float hy = c.y == 0 ? 0.0 : (c.x == 0 ? h0 : h1);
            local = base + float3(kAxisU[sideFace]) * (float(c.x) * pw) + float3(0, hy, 0);
            shade = kFaceShade[sideFace];
            nrm = float3(kNormal[sideFace]);
        }
        f = float2(c.x, c.y);
    } else if (face < 6) {
        if (kMirrorU[face] != 0) c.x = 1 - c.x;
        lightIndex = c.y == 0 ? c.x : 3 - c.x;
        uint cv = ((lightIndex < 2 ? qb.y : qb.z) >> ((lightIndex & 1) * 12)) & 0xFFF;
        uint ao = cv & 3;
        float3 subOff = RCModelOffset(qa.w);
        local = base + subOff + float3(kAxisU[face]) * (float(c.x) * pw) + float3(kAxisV[face]) * (float(c.y) * ph);
        static const uint kFlipU[6] = { 0, 0, 1, 0, 0, 1 };
        static const uint kFlipV[6] = { 1, 0, 1, 1, 1, 1 };
        f = float2(kFlipU[face] ? 1 - c.x : c.x, kFlipV[face] ? 1 - c.y : c.y);
        float aoNorm = float(ao) / 3.0;
        float aoCurve = smoothMode > 0.75 ? lerp(0.48, 1.0, pow(aoNorm, 0.85)) : lerp(0.45, 1.0, aoNorm);
        float faceShade = noShade != 0 ? 1.0 : lerp(kFaceShade[face], kFaceShadeSmooth[face], saturate((smoothMode - 0.5) * 2.0));
        shade = lerp(1.0, aoCurve, frame.settings.y) * faceShade;
        nrm = float3(kNormal[face]);
    } else if (face < 10) {
        bool back = (face & 1) == 1;
        if (back) c.x = 1 - c.x;
        lightIndex = c.y == 0 ? c.x : 3 - c.x;
        bool diagB = face >= 8;
        float3 subOff = RCModelOffset(qa.w);
        float along = float(c.x) * pw;
        local = base + subOff + float3(diagB ? pw - along : along, float(c.y) * ph, along);
        f = float2(c.x, 1 - c.y);
        shade = 0.96;
        nrm = float3(0, 1, 0);
    } else {
        float3 v0 = base - float3(1.0, 1.0, 1.0);
        float3 du = float3(float(SignExtend7(qb.w & 127)), float(SignExtend7((qb.w >> 7) & 127)), float(SignExtend7((qb.w >> 14) & 127))) / 16.0;
        float3 dv = float3(float(SignExtend7((qb.w >> 21) & 127)), float(SignExtend7((qa.w >> 10) & 127)), float(SignExtend7((qa.w >> 17) & 127))) / 16.0;
        uint nFace = min((qa.y >> 22) & 7, 5u);
        lightIndex = c.y == 0 ? c.x : 3 - c.x;
        local = v0 + du * float(c.x) + dv * float(c.y);
        f = float2(float(c.x), float(c.y));
        shade = noShade != 0 ? 1.0 : lerp(kFaceShade[nFace], kFaceShadeSmooth[nFace], saturate((smoothMode - 0.5) * 2.0));
        nrm = float3(kNormal[nFace]);
    }

    uint cvFinal = ((lightIndex < 2 ? qb.y : qb.z) >> ((lightIndex & 1) * 12)) & 0xFFF;
    float sky = float((cvFinal >> 2) & 31) / 30.0;
    float blk = float((cvFinal >> 7) & 31) / 30.0;

    if (rot == 1) f = float2(f.y, 1 - f.x);
    else if (rot == 2) f = float2(1 - f.x, 1 - f.y);
    else if (rot == 3) f = float2(1 - f.y, f.x);
    float2 uv = (uvr.xy + (uvr.zw - uvr.xy) * f) / 16.0;

    float lodScale = max(1.0, float(r.scale));
    float3 rel = float3(r.origin - frame.cameraBlock.xyz) - frame.cameraFrac.xyz + local * lodScale;
    float3 wpos = float3(r.origin & 1023) + local * lodScale;

    // Wind: plants bend from their roots, leaves flutter (offset is a pure function of world position so cube faces never split).
    // Keep `relBase` un-swayed for `o.relPos` so RT shadow/AO rays originate at the static RT geometry and don't flicker as leaves/plants sway.
    float3 relBase = rel;
    bool hideQuad = false;
    if (r.scale == 0) {
        uint cls = LMaterial(frame, texture);
        float tt = frame.fog.z;
        if (GRASS_BLADES && (cls == MAT_TUFT || cls == MAT_TALLGRASS)) hideQuad = true;   // the pack's blade cards replace these sprites
        if (cls == MAT_PLANT) {
            float hs = (face >= 6 && face < 10) || (face >= 2 && face < 6) ? float(c.y) : 0.0;
            float2 wv = LWind(wpos, tt) * (0.075 * hs * hs);
            rel.xz += wv;
            wpos.xz += wv;
        } else if (cls == MAT_LEAVES) {
            float2 wv = LWind(wpos * float3(1.7, 1.7, 1.7), tt * 1.4) * 0.018;
            rel.xz += wv;
            rel.y += wv.x * 0.4;
        }
    }

    VSOut o;
    o.position = mul(frame.viewProj, float4(rel, 1.0));
    o.position.z *= 1.0 - 0.0012 * float(r.level);
    if (hideQuad) o.position = float4(2.0, 2.0, 2.0, 1.0);
    o.uvw = float3(uv, float(texture));
    o.shade = shade;
    o.light = float2(sky, blk);
    o.dist = length(relBase);
    o.tint = SRGBToLinear(tintSRGB);
    o.relPos = relBase;
    o.normal = nrm;
    o.worldPos = wpos;
    o.flags = overlay | ((r.level & 15) << 1);
    return o;
}

float4 SampleBlock(VSOut i) {
    Texture2DArray<float4> blocks = ResourceDescriptorHeap[g_root.blockTextures];
    uint lodLevel = (i.flags >> 1) & 15;
    float4 c;
    if (lodLevel > 0) {
        float3 n = abs(i.normal);
        float2 st = n.y > 0.5 ? i.worldPos.xz : (n.x > 0.5 ? float2(i.worldPos.z, -i.worldPos.y) : float2(i.worldPos.x, -i.worldPos.y));
        c = blocks.SampleGrad(g_pointWrap, float3(frac(st), i.uvw.z), ddx(st), ddy(st));
    } else {
        c = blocks.Sample(g_pointWrap, i.uvw);
    }
    if ((i.flags & 1) != 0) {
        float4 o = blocks.Sample(g_pointWrap, float3(i.uvw.xy, i.uvw.z + 1));
        if (o.a >= 0.5) c.rgb = o.rgb * i.tint;
    } else {
        c.rgb *= i.tint;
    }
    return c;
}

float FaceShadeOf(float3 n) {
    float3 a = n * n;
    float top = n.y > 0.0 ? 1.0 : 0.5;
    return a.y * top + a.x * 0.6 + a.z * 0.8;
}

float GGX(float ndh, float a2) {
    float d = ndh * ndh * (a2 - 1.0) + 1.0;
    return a2 / (L_PI * d * d + 1e-6);
}

float TexelHeight(Texture2DArray<float4> t, int2 tc, int2 size, uint layer) {
    tc = ((tc % size) + size) % size;
    return LLuma(t.Load(int4(tc, layer, 0)).rgb);
}

/// Per-texel relief normal from the albedo's luminance (point-filtered: every texel gets its own facet, so dirt looks grainy,
/// wood fibrous). Works on the axis-aligned voxel faces, where the tangent frame is known from the normal.
float3 ReliefNormal(float3 N, float2 uv, uint layer, float strength, out float cavity) {
    cavity = 0.0;
    Texture2DArray<float4> blocks = ResourceDescriptorHeap[g_root.blockTextures];
    float w, h, e, l;
    blocks.GetDimensions(0, w, h, e, l);
    int2 size = int2(w, h);
    int2 tc = int2(floor(frac(uv) * float2(size)));
    float hc = TexelHeight(blocks, tc, size, layer);
    float hl = TexelHeight(blocks, tc + int2(-1, 0), size, layer);
    float hr = TexelHeight(blocks, tc + int2(1, 0), size, layer);
    float hd = TexelHeight(blocks, tc + int2(0, -1), size, layer);
    float hu = TexelHeight(blocks, tc + int2(0, 1), size, layer);
    float avg = max(0.02, (hl + hr + hd + hu + hc) * 0.2);
    float2 g = float2(hr - hl, hu - hd) * 0.5 / avg;   // relative gradient: independent of how bright the texel is
    cavity = saturate((hc - 0.25 * (hl + hr + hd + hu)) / avg);
    // World directions of increasing texture u (T) and v (B = downhill in the texture, i.e. world -Y on the sides) for each face, as the vertex
    // stage lays the quads out (kAxisU / kMirrorU / kFlipU / kFlipV). Getting a sign wrong here mirrors the relief on that one face, so bumps
    // read as dents and the light seems to come from a different side on e.g. the +Z faces than on the -Z faces.
    float3 T, B;
    float3 an = abs(N);
    if (an.y > 0.5)      { T = float3(1, 0, 0); B = float3(0, 0, N.y > 0.0 ? 1.0 : -1.0); }
    else if (an.x > 0.5) { T = float3(0, 0, N.x > 0.0 ? -1.0 : 1.0); B = float3(0, -1, 0); }
    else                 { T = float3(N.z > 0.0 ? 1.0 : -1.0, 0, 0); B = float3(0, -1, 0); }
    g = clamp(g, -1.2, 1.2);
    return normalize(N - (T * g.x + B * g.y) * strength * 0.15);
}

/// Procedural lawn: layered tapered blades with per-blade lean, wind sway, dark roots and light tips.
float3 GrassBlades(float2 wxz, float3 baseAlb, float t, float3 N, out float3 bladeN, out float tipAmt) {
    float3 col = baseAlb * 0.42;   // shadowed soil / overlapping blades between the visible ones
    bladeN = N;
    tipAmt = 0.0;
    float best = -1.0;
    [unroll]
    for (int L = 0; L < 4; L++) {
        float density = 4.0 + 2.6 * float(L);
        float2 p = wxz * density + float(L) * 17.31;
        float2 cell = floor(p);
        float2 f = frac(p);
        float h1 = LHash21(cell + float(L) * 3.7);
        float h2 = LHash21(cell.yx * 1.31 + 9.1 + float(L));
        float h3 = LHash21(cell * 0.77 + 41.0 - float(L));
        float2 centre = 0.2 + 0.6 * float2(h1, h2);
        float2 wind = LWind(float3(wxz.x, 0.0, wxz.y), t);
        float ang = h3 * 6.2831853 + wind.x * 0.45 + wind.y * 0.2;
        float2 dir = float2(cos(ang), sin(ang));
        float2 perp = float2(-dir.y, dir.x);
        float2 q = f - centre;
        float along = dot(q, dir), across = dot(q, perp);
        float len = 0.55 + 0.5 * h2;
        float tt = along / len;
        float halfW = 0.15 * (1.0 - tt) + 0.02;
        if (tt > 0.0 && tt < 1.0 && abs(across) < halfW && tt + 0.02 * float(L) > best) {
            best = tt + 0.02 * float(L);
            float3 tipCol = baseAlb * float3(1.16, 1.20, 0.88);
            float3 rootCol = baseAlb * float3(0.38, 0.43, 0.32);
            col = lerp(rootCol, tipCol, smoothstep(0.0, 0.95, tt)) * (0.82 + 0.36 * h3);
            bladeN = normalize(N + float3(dir.x, 0.0, dir.y) * (0.25 + 0.6 * tt));
            tipAmt = tt;
        }
    }
    return col;
}

/// One card of the lawn: three tapered, bowed blades side by side (uv.y runs root to tip). Returns false outside the blades.
bool BladeCard(float2 uv, uint seed, float3 tint, uint layer, bool useTex, out float3 rgb) {
    rgb = 0.0;
    Texture2DArray<float4> atlas = ResourceDescriptorHeap[g_root.blockTextures];
    float sd = float(seed);
    float bestV = 2.0;
    float3 col = 0.0;
    [unroll]
    for (int b = 0; b < 3; b++) {
        float hb = LHash21(float2(sd * 0.0137 + float(b) * 3.1, sd * 0.0071 + 5.0));
        float hc = LHash21(float2(sd * 0.0213 + 7.0, float(b) * 5.3 + sd * 0.0019));
        float x0 = 0.18 + 0.32 * float(b) + (hb - 0.5) * 0.14;
        float hgt = 0.62 + 0.38 * frac(hb * 7.13);
        float v = uv.y / hgt;
        if (v >= 1.0) continue;
        float cx = x0 + (hc - 0.5) * 0.55 * v * v;                 // bowed blade
        float hw = 0.086 * (1.0 - v) + 0.022;                         // wider tip avoids sub-pixel blade popping
        float dx = abs(uv.x - cx);
        if (dx < hw && v < bestV) {
            bestV = v;
            float2 tuv = float2(frac(hb * 13.7 + 0.31), frac(hc * 9.3 + 0.17));
            float3 tex = useTex ? atlas.SampleLevel(g_pointWrap, float3(tuv, float(layer)), 0).rgb : float3(0.34, 0.46, 0.26);
            float vein = 1.0 - 0.18 * (1.0 - smoothstep(0.0, 0.3, dx / hw));
            // Keep grass blades rich and deep without turning roots pitch-black in shadow or blowing out tips in sunlight.
            col = tex * tint * lerp(0.38, 0.86, smoothstep(0.0, 1.0, v)) * (0.85 + 0.24 * hc) * vein * float3(0.84, 1.0, 0.68);
        }
    }
    if (bestV > 1.5) return false;
    rgb = col;
    return true;
}

/// Fluffy leaves: replaces the cube's cutout face by a clump of small, randomly oriented, textured leaf cards.
/// The pixel's view ray is intersected analytically with the cards of its own cell and of the cell it runs into (so neighbouring leaf
/// blocks share cards across their common face and a canopy reads as one connected mass); cards hash from absolute cell
/// coordinates (stable, no shimmer) and sway in the wind. The nearest solid texel wins, otherwise the fragment is discarded so
/// the ray continues into the interior.
bool LeafCards(float3 wp, float3 N, float3 rd, uint layer, float dist, float time, out float3 rgb, out float3 cardN) {
    rgb = 0.0; cardN = N;
    Texture2DArray<float4> atlas = ResourceDescriptorHeap[g_root.blockTextures];
    float3 cell0 = floor(wp - N * 0.5);
    float lod = clamp(log2(max(dist, 1.0) * 0.18), 0.0, 3.0);
    int nCards = dist < 26.0 ? 14 : (dist < 44.0 ? 10 : 7);   // fewer cards per cell far away: same coverage statistics, less work
    float best = 1e9;
    bool found = false;
    [loop]
    for (int cc = 0; cc < 2; cc++) {
        float3 cell = cell0;
        float tMinCell = 0.0;
        if (cc == 1) {
            // the cell the ray leaves cell0 through
            float3 o0 = wp - cell0;
            float3 lim = select(rd > 0.0, 1.0 - o0, -o0);
            float3 tt = lim / (rd + select(rd >= 0.0, 1e-5, -1e-5));
            float tx = min(tt.x, min(tt.y, tt.z));
            float3 stepv = (tt.x <= tt.y && tt.x <= tt.z) ? float3(sign(rd.x), 0, 0) : ((tt.y <= tt.z) ? float3(0, sign(rd.y), 0) : float3(0, 0, sign(rd.z)));
            cell = cell0 + stepv;
            tMinCell = max(tx - 0.2, 0.0);
        }
        float3 o = wp - cell;
        float2 wind = LWind(cell + 0.5, time * 1.3);
        [loop]
        for (int k = 0; k < nCards; k++) {
            float3 h = LHash33(cell * 1.37 + float(k) * 7.13 + 0.5);
            float3 h2 = LHash33(cell.zxy * 0.73 + float(k) * 3.31 + 11.0);
            float3 c = 0.05 + 0.90 * h;
            c.xz += wind * (0.01 + 0.012 * h2.z) * (0.3 + c.y);
            float3 n = normalize(h2 * 2.0 - 1.0 + 1e-3);
            float dn = dot(rd, n);
            if (abs(dn) < 0.1) continue;
            float t = dot(c - o, n) / dn;
            if (t < tMinCell || t >= best) continue;
            float3 hp = o + rd * t;
            float3 d = hp - c;
            float3 T, B;
            LBasis(n, T, B);
            float a = h.y * 6.2831853;
            float ca = cos(a), sa = sin(a);
            float u = dot(d, T) * ca - dot(d, B) * sa;
            float v = dot(d, T) * sa + dot(d, B) * ca;
            float sz = (0.32 + 0.14 * h.z) * (nCards == 14 ? 1.0 : (nCards == 10 ? 1.12 : 1.3));
            if (abs(u) > sz || abs(v) > sz) continue;
            float3 wpHit = cell + hp;                       // overhang is allowed up to 0.2 outside the face's own block
            float3 q = wpHit - cell0;
            if (any(q < -0.2) || any(q > 1.2)) continue;
            float4 tx = atlas.SampleLevel(g_linearClamp, float3(float2(u, v) / (2.0 * sz) + 0.5, float(layer)), max(lod, clamp(dist / 14.0, 0.0, 2.0)));
            if (tx.a < 0.5) continue;
            best = t;
            rgb = tx.rgb * (0.78 + 0.44 * h.z) * lerp(float3(1, 1, 1), float3(1.12, 1.05, 0.7), h2.x * 0.35);
            cardN = dn > 0.0 ? -n : n;
            found = true;
        }
        if (found) break;
    }
    return found;
}

/// Rain on plain glass (a cutout block: its clear texels are normally discarded). Beads that have gathered on the pane, and the thin trails
/// they leave, keep their pixels instead: beads as dark refractive lenses that reflect the sky, trails as a stipple the temporal accumulation
/// turns into a faint film. Returns alpha < 0 where the texel stays clear.
float4 GlassDripPixel(VSOut i, ConstantBuffer<FrameConstants> frame) {
    float3 N = normalize(i.normal);
    if (abs(N.y) > 0.5) return float4(0, 0, 0, -1);
    float rn = LWetness(frame) * LRainExposure(frame, i.worldPos, N, i.light.x);
    if (rn < 0.02) return float4(0, 0, 0, -1);
    float bead;
    float wk = saturate(rn * 1.6);
    float4 dr = LRainDrips(i.worldPos, N, frame.fog.z, saturate(rn * 1.4), bead);
    float beadM = bead * wk;
    float trailM = max(dr.w * wk - beadM, 0.0);
    float keep = max(beadM * 0.97, trailM * 0.6);
    if (keep < 0.02) return float4(0, 0, 0, -1);
    float noise = frac(LIGN(i.position.xy, 0.0) + frame.prevCamDelta.w * 0.61803398875);
    if (noise > keep) return float4(0, 0, 0, -1);
    float3 V = -normalize(i.relPos);
    LLight key = LKeyLight(frame);
    float3 Nd = normalize(N + dr.xyz * 1.1 * beadM);
    float3 R = reflect(-V, Nd);
    float3 env = LSky(float3(R.x, max(R.y, 0.05), R.z), frame, 4, 2);
    float3 ground = LAmbient(float3(0, 1, 0), frame, key) * float3(0.10, 0.16, 0.07);
    float3 col = lerp(ground, env, smoothstep(-0.25, 0.3, R.y)) * lerp(0.6, 1.15, beadM);   // a bead flips and darkens what is behind it
    col += env * pow(saturate(dot(Nd, float3(0, 0.6, 0.8))), 8.0) * 0.5 * beadM;             // bright sky glint on the rim
    float fogV = LVanillaFog(i.dist, frame);
    if (frame.settings.z > 0.5 || frame.fogColor.w > 0.5) col = LApplyFog(col, i.dist, normalize(i.relPos), frame, fogV);
    return float4(col / L_SCENE_K, L_SCENE_A);
}

float4 TerrainShade(VSOut i, inout RCGuides guides) {
    ConstantBuffer<FrameConstants> frame = ResourceDescriptorHeap[g_root.frameConstants];
    uint lod = (i.flags >> 1) & 15;
    if (lod != 0) {
        float3 p = frame.cameraFrac.xyz + i.relPos - normalize(i.normal) * 0.01;
        if (FullDetailCovers(frame, frame.cameraBlock.x + int(floor(p.x)), frame.cameraBlock.z + int(floor(p.z)))) discard;
    }
    uint layer = uint(i.uvw.z + 0.5);
    uint mat = LMaterial(frame, layer);
    if (lod != 0 && mat != MAT_SNOW) mat = MAT_STANDARD;   // distant snow keeps the near snow's brightness
    bool bladeCard = (i.flags & FLAG_BLADE) != 0u;
    bool leafCard = (i.flags & FLAG_LEAFCARD) != 0u;
    bool card = bladeCard || leafCard;
    if (bladeCard) mat = MAT_GRASS;
    bool clump = (mat == MAT_LEAVES) && i.dist < 40.0 && LEAF_CLUMPS && !card;   // beyond this the canopy is a filtered, solid surface: per-texel / per-card alpha tests there only sparkle while the camera moves
    // Far canopy: individual cubes must not show. Per-block tint, vertex AO and shadows fade into smooth canopy-level values with distance.
    float farLeaf = (mat == MAT_LEAVES && !card) ? smoothstep(16.0, 56.0, i.dist) : 0.0;
    float4 c;
    if (bladeCard) {
        float3 brgb;
        if (!BladeCard(i.uvw.xy, i.flags >> 8, i.tint, layer, (i.flags & FLAG_NOTEX) == 0u, brgb)) discard;
        c = float4(brgb, 1.0);
    } else {
        c = SampleBlock(i);
    }
#if RAIN_DRIPS
    if (!clump && c.a < 0.5 && mat == MAT_GLASS && lod == 0) {
        float4 gd = GlassDripPixel(i, frame);
        if (gd.a < 0.0) discard;
        return gd;
    }
#endif
    if (!clump && mat == MAT_LEAVES && !card && lod == 0 && i.dist > 18.0) {
        // Distant leaves: blend toward the mip-filtered texture (colour and coverage), so the alpha test stops flipping texels on and off as
        // the camera moves. At the far end the filtered coverage is solid and the canopy reads as one mass.
        Texture2DArray<float4> lt = ResourceDescriptorHeap[g_root.blockTextures];
        float lw = smoothstep(18.0, 44.0, i.dist);
        float4 lf = lt.SampleLevel(g_linearClamp, i.uvw, lerp(0.0, 3.0, lw));
        c.rgb = lerp(c.rgb, (lf.rgb / max(lf.a, 0.25)) * i.tint, lw);   // un-premultiply: transparent texels carry no colour
        c.a = lerp(c.a, saturate(lf.a * 1.7), lw);
    }
    if (!clump && c.a < 0.5) discard;
    float3 albedo = max(c.rgb, 0.0);

    float3 N = normalize(i.normal);
    float3 V = -normalize(i.relPos);
    if (card && dot(N, V) < 0.0) N = -N;                                   // cards are double-sided: light the side that faces the viewer
    if (bladeCard) N = normalize(N * 0.4 + float3(0, 1, 0) * 0.6);          // lawn blades shade like the ground they stand on (soft, matte)
    uint dim = LDimension(frame);
    float3 cardN = N;
    if (clump) {
        float3 crgb;
        if (!LeafCards(i.worldPos, N, normalize(i.relPos), layer, i.dist, frame.fog.z, crgb, cardN)) discard;
        albedo = crgb * i.tint;
    }
    LLight key = LKeyLight(frame);
    float frameIdx = frame.prevCamDelta.w;
    // Stable per-pixel base pattern (interleaved gradient noise).
    // When RC_DLSS_RR is active, shift per frame by golden-ratio sequences for the neural denoiser.
    // Without RR (e.g. iOS), keep shadow and AO rays temporally locked so shadows never flicker.
#if RC_DLSS_RR
    float seqT = clump ? 0.0 : frameIdx;
#else
    float seqT = 0.0;
#endif
    float noise = frac(LIGN(i.position.xy, 0.0) + seqT * 0.61803398875);
    float noise2 = frac(LIGN(i.position.xy + 31.0, 0.0) + seqT * 0.75487766625);
    float t = frame.fog.z;
#if DBG1
    t = 0.0;
#endif

    // ---- Material parameters (per block-texture class) ----
    float rough = 1.0, specW = 0.0, envW = 0.0, metal = 0.0, F0 = 0.04, bump = 0.9, foliage = 0.0, emissive = 0.0;
    float3 emisTint = 1.0;
    switch (mat) {
        case MAT_GRASS:    bump = 0.0; foliage = 0.55; break;
        case MAT_LEAVES:   bump = 0.5; foliage = 1.0; break;
        case MAT_PLANT:    bump = 0.3; foliage = 1.0; break;
        case MAT_OBSIDIAN: bump = 0.12; rough = 0.09; specW = 1.0; envW = 0.55; F0 = 0.045; break;
        case MAT_METAL:    bump = 0.25; rough = 0.30; specW = 1.0; envW = 1.0; metal = 1.0; break;
        case MAT_STONE:    bump = 0.7; break;
        case MAT_POLISHED: bump = 0.20; rough = 0.34; specW = 0.35; envW = 0.20; F0 = 0.04; break;
        case MAT_ICE:      bump = 0.15; rough = 0.14; specW = 0.8; envW = 0.55; F0 = 0.04; break;
        case MAT_CLOTH:    bump = 0.45; break;
        case MAT_WOOD:     bump = 1.15; break;
        case MAT_GRANULAR: bump = 1.5; break;
        case MAT_SNOW:     bump = 0.35; break;
        case MAT_EMISSIVE: {
            bump = 0.3;
            emissive = (dim == 1u && NETHER_ATMOSPHERE) ? 4.2 : 2.6;
#if NETHER_ATMOSPHERE
            // lava / magma: the bright cells of the texture glow hard, the dark crust between them barely, and the whole surface slowly breathes
            if (dim == 1u && albedo.r > 1.8 * albedo.b && albedo.g < 0.85 * albedo.r) {
                float lv = smoothstep(0.05, 0.45, LLuma(albedo));
                float breathe = 0.5 + 0.5 * sin(frame.fog.z * 0.9 + dot(floor(i.worldPos.xz * 0.5), float2(1.7, 2.9)));
                emissive *= lerp(0.18, 1.55, lv) * (0.88 + 0.24 * breathe);
                emisTint = float3(1.0, lerp(1.0, 2.3, lv), lerp(1.0, 3.0, lv * lv));   // the hottest cells run orange-yellow instead of flat red
            }
#endif
            break;
        }
        default: break;
    }

    // ---- Surface detail: relief normal / procedural grass blades ----
    float3 Nb = N;
    float cavity = 0.0;
    float tip = 0.0;
    if (clump || card) bump = 0.0;
    if (lod == 0 && bump > 0.0) {
        bump *= 1.0 - smoothstep(8.0, 30.0, i.dist);
        Nb = ReliefNormal(N, i.uvw.xy, layer, bump, cavity);
        albedo *= 1.0 + (cavity - 0.4) * 0.10 * saturate(bump);
    }
    if (mat == MAT_SNOW) {
        // Vanilla snow is nearly pure white: in sunlight it clips to a flat sheet. Keep it under the shoulder and give it soft drifts that run
        // across block edges, so it catches the light like a surface.
        albedo = lerp(float3(LLuma(albedo), LLuma(albedo), LLuma(albedo)), albedo, 0.6) * float3(0.60, 0.63, 0.67);
        if (N.y > 0.7) {
            float2 sp = i.worldPos.xz;
            float df = 1.0 - smoothstep(40.0, 110.0, i.dist);
            float d0 = LNoise3(float3(sp.x * 0.33, 2.0, sp.y * 0.47)) + 0.45 * LNoise3(float3(sp.x * 1.1, 7.0, sp.y * 1.5));
            float dx = LNoise3(float3((sp.x + 0.3) * 0.33, 2.0, sp.y * 0.47)) + 0.45 * LNoise3(float3((sp.x + 0.3) * 1.1, 7.0, sp.y * 1.5));
            float dz = LNoise3(float3(sp.x * 0.33, 2.0, (sp.y + 0.3) * 0.47)) + 0.45 * LNoise3(float3(sp.x * 1.1, 7.0, (sp.y + 0.3) * 1.5));
            Nb = normalize(Nb + float3(d0 - dx, 0.0, d0 - dz) * (1.5 * df));
            albedo *= lerp(1.0, 0.90 + 0.14 * d0 / 1.45, df);
        }
    }
    if (mat == MAT_GRASS && lod == 0 && N.y > 0.5 && !bladeCard) {
#if GRASS_BLADES
        // The blades are real geometry now (meshExpansion): the top face is just the ground between them, a little darker in the blades' shade.
        albedo *= 0.68;
#else
        float fade = 1.0 - smoothstep(8.0, 26.0, i.dist);
        if (fade > 0.001) {
            float3 bn;
            float3 bladeCol = GrassBlades(i.worldPos.xz, albedo, t, N, bn, tip);
            albedo = lerp(albedo, bladeCol, fade);
            Nb = normalize(lerp(N, bn, fade));
        }
#endif
    }
    if (mat == MAT_LEAVES && lod == 0) {
        // Per-block tint variation and (for the cutout fallback) a rounded normal so every block reads as a puffy bundle of leaves
        float3 cell = floor(i.worldPos - N * 0.5);
        float h1 = LHash21(cell.xz * 1.7 + cell.y * 13.1);
        float h2 = LHash21(cell.zx * 2.3 + cell.y * 5.7 + 3.0);
        albedo *= lerp(1.0, lerp(0.74, 1.2, h1), 1.0 - 0.92 * farLeaf) * lerp(float3(1, 1, 1), float3(1.14, 1.07, 0.66), h2 * 0.4 * (1.0 - 0.9 * farLeaf));
        float3 loc = frac(i.worldPos) - 0.5;
        Nb = (clump || leafCard) ? cardN : normalize(lerp(Nb, normalize(loc + N * 0.15), 0.6));
        if (!clump && !leafCard) Nb = normalize(lerp(Nb, normalize(N + float3(0, 1.2, 0)), farLeaf * 0.7));
    }
    if (foliage > 0.0 && mat != MAT_GRASS) {
        // roots darker than tips on cross plants (v runs bottom -> top on these quads); leaves get a faint inner shadow
        float v = (mat == MAT_PLANT) ? saturate(1.0 - i.uvw.y) : 0.5;
        albedo *= (mat == MAT_PLANT) ? lerp(0.55, 1.15, v) : lerp(0.82, 1.08, cavity);
    }

    // ---- Rain: wet stone and puddles (only mineral surfaces; dirt, grass, wood and leaves never turn glossy) ----
    float puddle = 0.0, damp = 0.0;
#if PUDDLES
    if ((mat == MAT_STONE || mat == MAT_POLISHED) && lod == 0 && N.y > 0.7) {
        float wetG = LWetness(frame) * float(PUDDLE_INTENSITY);
        if (wetG > 0.01) {
            float2 wxz = i.worldPos.xz;
            float low = LNoise3(float3(wxz.x * 0.21, 1.3, wxz.y * 0.21)) * 0.65 + LNoise3(float3(wxz.x * 0.63, 4.7, wxz.y * 0.63)) * 0.35;
            float pool = saturate(0.55 - (cavity - 0.4) * 0.9);   // dark / recessed texels collect water first
            float m = low + pool * 0.22;
            puddle = smoothstep(0.66 - wetG * 0.30, 0.80 - wetG * 0.26, m) * smoothstep(0.05, 0.4, wetG);
            damp = saturate(wetG * 1.25);
            albedo *= lerp(1.0, 0.66, damp) * lerp(1.0, 0.62, puddle);
            rough = lerp(lerp(rough, 0.38, damp), 0.035, puddle);
            F0 = lerp(F0, 0.02, puddle);
            specW = max(specW, damp * 0.35 + puddle * 0.9);
            envW = max(envW, damp * 0.18 + puddle * 1.0);
            float2 rr = LRainRipple(wxz, t) * puddle;
            Nb = normalize(lerp(Nb, N, puddle) + float3(rr.x, 0.0, rr.y) * 0.9);
        }
    }
#endif

    // ---- Rain on everything exposed: darker wet surfaces, droplet splash rings on upward faces, runnels on slick vertical faces ----
    float exposed = LRainExposure(frame, i.worldPos, N, i.light.x);   // rain heightmap when the engine provides it, else the sky light
    float rainNow = LWetness(frame) * exposed;                  // wet look: lingers after the rain
    float rainActive = LRainLevel(frame) * exposed;             // splashes only while it actually rains
    float splash = 0.0, dripMask = 0.0;
    if (rainNow > 0.02 && lod == 0 && mat != MAT_EMISSIVE && mat != MAT_PLANT) {
        albedo *= lerp(1.0, (mat == MAT_LEAVES) ? 0.86 : 0.78, rainNow);
#if !RAIN_STREAKS
        if (N.y > 0.7) {
            float2 rr2 = LRainRipple(i.worldPos.xz * 1.5 + 3.7, t);
            splash = saturate(length(rr2) * 2.4) * rainActive;
        }
#endif
#if RAIN_DRIPS
        if (abs(N.y) < 0.5 && (mat == MAT_METAL || mat == MAT_POLISHED || mat == MAT_ICE || mat == MAT_OBSIDIAN)) {
            float bead;
            float wk = saturate(rainNow * 1.6);
            float4 dr = LRainDrips(i.worldPos, N, t, saturate(rainNow * 1.4), bead);
            dripMask = dr.w * wk;
            float beadM = bead * wk;
            Nb = normalize(Nb + dr.xyz * 1.1 * beadM);
            albedo *= lerp(1.0, 0.55, beadM) * lerp(1.0, 0.86, max(dripMask - beadM, 0.0));
            rough = lerp(rough, 0.04, dripMask);
            envW = max(envW, dripMask * 0.9);
            specW = max(specW, dripMask);
        }
#endif
    }

    // Dynamic held lights
    float2 light = i.light;
    int dynCount = min(frame.dynLightInfo.x, 8);
    for (int k = 0; k < dynCount; k++) {
        float4 dl = frame.dynLights[k];
        float range = dl.w * 0.65;
        if (range > 0.0) light.y = max(light.y, saturate(1.0 - length(i.relPos - dl.xyz) / range) * (dl.w / 15.0) * 0.65);
    }

    float skyL = light.x;
    float skyVis = (dim == 1u && NETHER_ATMOSPHERE) ? 1.0 : skyL * skyL;   // the Nether has no sky light: its haze-coloured ambient is uniform
    float keyVis = smoothstep(0.12, 0.72, skyL);
    float ndl = clump ? abs(dot(Nb, key.dir)) * 0.85 + 0.15 : dot(Nb, key.dir);
    float ndlGeo = dot(N, key.dir);

    float ao = card ? 1.0 : saturate(i.shade / max(FaceShadeOf(N), 0.2));
    ao = lerp(ao, 1.0, 0.15);
    ao = lerp(ao, 0.85, farLeaf);

    // ---- Shadows and contact AO via inline ray tracing ----
    float3 vis = card ? float3(i.shade, i.shade, i.shade) : float3(1, 1, 1);
    float rtAO = 1.0;
    bool rtOn = (lod == 0) && LRTReady(frame);
#if DBG2
    rtOn = false;
#endif
    float3 P = i.relPos + N * 0.03;
    float fadeRT = 1.0 - smoothstep(46.0, 70.0, i.dist);
    // With ray tracing the shadow rays decide where sun reaches (windows, doors, cave mouths); the vanilla sky light only gates what is out of range
    if (rtOn) keyVis = lerp(keyVis, 1.0, fadeRT);
#if RT_SHADOWS
    if (rtOn && !card && ndlGeo > 0.0 && keyVis > 0.01 && dot(key.color, 1.0) > 0.001) {
#if RC_DLSS_RR
        float3 lit = 0.0;
        const int kShadowRays = 2;
        [loop]
        for (int s = 0; s < kShadowRays; s++) {
            float2 xi = frac(float2(noise + 0.5 * float(s) + 0.37, noise2 * 1.618 + 0.5 * float(s)));
            float3 dir = LConeDir(key.dir, key.radius * 1.4 * (1.0 + 7.0 * farLeaf), xi);
            lit += LShadowTransmit(frame, P, dir, 96.0, g_root.blockTextures);
        }
        lit /= float(kShadowRays);
#else
        // Without a neural denoiser, avoid screen-space random jitter that boils when moving the camera.
        float3 lit = LShadowTransmit(frame, P, key.dir, 96.0, g_root.blockTextures);
#endif
        vis = lerp(float3(0.88, 0.88, 0.88), lit, fadeRT);
        vis = lerp(float3(0.06, 0.06, 0.06), float3(1, 1, 1), vis);   // umbra keeps a little scattered sun
    }
#endif
#if RT_GI
    if (rtOn && !card) {
#if RC_DLSS_RR
        float2 xi = frac(float2(noise2 + 0.21, noise + 0.77));
        float3 dir = LCosineDir(N, xi);
#else
        // World-space stabilized direction so AO doesn't shimmer as the camera moves.
        float2 wh = float2(LHash21(floor(i.worldPos.xz * 2.0) + floor(i.worldPos.y * 2.0) * 7.3),
                           LHash21(floor(i.worldPos.zx * 2.0) + floor(i.worldPos.y * 2.0) * 13.7 + 19.0));
        float3 dir = normalize(N + (LCosineDir(N, wh) - N) * 0.45);
#endif
        float occ = LOcclusionRay(frame, P, dir, 2.8, g_root.blockTextures);
        rtAO = lerp(1.0, 1.0 - 0.62 * occ, fadeRT);
        rtAO = lerp(rtAO, 0.82, farLeaf);
    }
#endif

    // ---- Diffuse lighting ----
    float wrap = foliage * 0.35;
    float diffTerm = saturate((ndl * 0.65 + ndlGeo * 0.35 + wrap) / (1.0 + wrap));
    float3 direct = key.color * diffTerm * vis * keyVis;
    // Foliage is thin: light behind the leaf shines through, tinted by the leaf itself
    float3 transl = 0.0;
    if (foliage > 0.0) {
        float behind = saturate(-ndlGeo * 0.5 + 0.5);
        float toward = pow(saturate(dot(-V, key.dir) * 0.5 + 0.5), 3.0);
        float tf = (mat == MAT_GRASS) ? tip : 0.6;
        transl = key.color * behind * toward * (0.55 + 0.6 * tf) * foliage * keyVis * lerp(0.35, 1.0, LLuma(vis));
    }
    float3 ambient = LAmbient(Nb, frame, key);
    float3 sky = ambient * lerp(0.06, 1.0, skyVis) * ao * rtAO;

    float3 torch;
#ifdef TORCH_COLOR_TEMP_AMBER
    torch = float3(1.0, 0.42, 0.12);
#elif defined(TORCH_COLOR_TEMP_NEUTRAL)
    torch = float3(1.0, 0.85, 0.68);
#else
    torch = float3(1.0, 0.58, 0.24);
#endif
    float blkL = pow(light.y, 2.2) * float(BLOCKLIGHT_STRENGTH) * frame.lightmap.y;
    float3 blockLight = torch * blkL * 2.6 * ao * lerp(0.7, 1.0, rtAO);
    float3 nightVision = frame.nightVision.rgb * 1.5;

    float3 diffAlb = albedo * (1.0 - metal * 0.92);
    float3 diffuse = diffAlb * (direct + sky + blockLight + nightVision + transl);
    diffuse += albedo * emisTint * emissive * 1.6;

    // ---- Specular: only for genuinely shiny classes; rough materials get nothing ----
    float3 spec = 0.0;
#if PBR_SPECULAR
    if (specW > 0.0 || envW > 0.0) {
        float r = clamp(rough * (0.6 + 0.8 * float(PBR_ROUGHNESS)), 0.04, 0.95);
        float a = r * r;
        float3 f0 = lerp(float3(F0, F0, F0), albedo, metal);
        float3 H = normalize(key.dir + V);
        float ndh = saturate(dot(Nb, H)), ndv = saturate(dot(Nb, V)), vdh = saturate(dot(V, H));
        float3 Fs = f0 + (1.0 - f0) * pow(1.0 - vdh, 5.0);
        float kk = r * 0.5 + 0.0001;
        float G = 1.0 / ((saturate(ndl) * (1.0 - kk) + kk) * (ndv * (1.0 - kk) + kk) + 1e-4);
        spec += min(key.color * Fs * (GGX(ndh, a * a) * G * 0.25 * saturate(ndl) * vis * keyVis * specW), 12.0);
        float3 R = reflect(-V, Nb);
        float3 Fe = f0 + (max(1.0 - r, f0) - f0) * pow(1.0 - ndv, 5.0);
        if (envW > 0.0) {
            float3 env = LSky(R, frame, 4, 2);
            float3 rcol = env;
#if RT_REFLECTIONS
            if (rtOn && (metal > 0.5 || mat == MAT_OBSIDIAN) && R.y > -0.2) {
                LRTHit rh = LTraceClosest(frame, P, R, 60.0, g_root.blockTextures);
                if (rh.hit) {
                    rcol = lerp(env, LShadeHit(rh, frame, key, ambient), fadeRT);
                    guides.hitDistance = rh.t;
                }
            }
#endif
            spec += rcol * Fe * envW * lerp(0.08, 1.0, skyVis) * rtAO;
        }
    }
#endif

    float3 lit = diffuse + spec;
    lit += splash * LAmbient(float3(0, 1, 0), frame, key) * 0.55;
#if RC_DLSS_RR
    // Guide buffers for DLSS Ray Reconstruction (shaderpack_guides.hlsli): what the lighting above is multiplied by.
    guides.diffuseAlbedo = diffAlb;
    guides.normal = Nb;
    if (specW > 0.0 || envW > 0.0) {
        float gr = clamp(rough * (0.6 + 0.8 * float(PBR_ROUGHNESS)), 0.04, 0.95);
        float3 gf0 = lerp(float3(F0, F0, F0), albedo, metal);
        guides.specularAlbedo = RCEnvBRDFApprox(gf0, gr, saturate(dot(Nb, V))) * saturate(max(specW, envW));
        guides.roughness = gr;
    } else {
        guides.roughness = 1.0;
    }
#endif

    float fogV = LVanillaFog(i.dist, frame);
    if (frame.settings.z > 0.5 || frame.fogColor.w > 0.5) {
        lit = LApplyFog(lit, i.dist, normalize(i.relPos), frame, fogV);
    }
    return float4(lit / L_SCENE_K, L_SCENE_A);
}

[RootSignature(RC_ROOTSIG)]
TerrainOut TerrainPS(VSOut i) {
    RCGuides guides = RCDefaultGuides(normalize(i.normal));
    TerrainOut o;
    o.color = TerrainShade(i, guides);
    RC_WRITE_GUIDES(o, guides);
    return o;
}
