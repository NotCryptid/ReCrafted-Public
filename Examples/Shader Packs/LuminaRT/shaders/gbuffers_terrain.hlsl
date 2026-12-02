// LuminaRT terrain: key light with inline-DXR soft shadows + contact AO, sky-tinted ambient, GGX/sky-reflection specular, aerial perspective.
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

static const float kFaceShade[6]       = { 0.50, 1.00, 0.80, 0.80, 0.60, 0.60 };
static const float kFaceShadeSmooth[6] = { 0.54, 1.00, 0.83, 0.83, 0.66, 0.66 };

float3 SRGBToLinear(float3 c) { return pow(max(c, 0.0), 2.2); }
int SignExtend5(uint v) { return (v & 16) != 0 ? int(v | 0xFFFFFFE0u) : int(v & 31u); }
int SignExtend7(uint v) { return (v & 64) != 0 ? int(v | 0xFFFFFF80u) : int(v & 127u); }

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

    uint corner = ((vid & 3) + flipDiag) & 3;
    uint2 c = uint2(corner == 1 || corner == 2 ? 1 : 0, corner >= 2 ? 1 : 0);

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
        float3 subOff = float3(float(SignExtend5((qa.w >> 10) & 31)), float(SignExtend5((qa.w >> 15) & 31)), float(SignExtend5((qa.w >> 20) & 31))) / 32.0;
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
        float3 subOff = float3(float(SignExtend5((qa.w >> 10) & 31)), float(SignExtend5((qa.w >> 15) & 31)), float(SignExtend5((qa.w >> 20) & 31))) / 32.0;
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

    // Wind: plants bend from their roots, leaves flutter (offset is a pure function of world position so cube faces never split)
    if (r.scale == 0) {
        uint cls = LMaterial(frame, texture);
        float tt = frame.fog.z;
        if (cls == MAT_PLANT) {
            float hs = (face >= 6 && face < 10) || (face >= 2 && face < 6) ? float(c.y) : 0.0;
            float2 wv = LWind(wpos, tt) * (0.075 * hs * hs);
            rel.xz += wv;
            wpos.xz += wv;
        } else if (cls == MAT_LEAVES) {
            float2 wv = LWind(wpos * float3(1.7, 1.7, 1.7), tt * 1.4) * 0.035;
            rel.xz += wv;
            rel.y += wv.x * 0.4;
        }
    }

    VSOut o;
    o.position = mul(frame.viewProj, float4(rel, 1.0));
    o.position.z *= 1.0 - 0.0012 * float(r.level);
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
    float3 T, B;
    float3 an = abs(N);
    if (an.y > 0.5) { T = float3(1, 0, 0); B = float3(0, 0, 1); }
    else if (an.x > 0.5) { T = float3(0, 0, 1); B = float3(0, 1, 0); }
    else { T = float3(1, 0, 0); B = float3(0, 1, 0); }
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
            float3 tipCol = baseAlb * float3(1.28, 1.34, 0.78);
            float3 rootCol = baseAlb * float3(0.34, 0.42, 0.26);
            col = lerp(rootCol, tipCol, smoothstep(0.0, 0.95, tt)) * (0.82 + 0.36 * h3);
            bladeN = normalize(N + float3(dir.x, 0.0, dir.y) * (0.25 + 0.6 * tt));
            tipAmt = tt;
        }
    }
    return col;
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
        for (int k = 0; k < 14; k++) {
            float3 h = LHash33(cell * 1.37 + float(k) * 7.13 + 0.5);
            float3 h2 = LHash33(cell.zxy * 0.73 + float(k) * 3.31 + 11.0);
            float3 c = 0.05 + 0.90 * h;
            c.xz += wind * (0.02 + 0.025 * h2.z) * (0.3 + c.y);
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
            float sz = 0.32 + 0.14 * h.z;
            if (abs(u) > sz || abs(v) > sz) continue;
            float3 wpHit = cell + hp;                       // overhang is allowed up to 0.2 outside the face's own block
            float3 q = wpHit - cell0;
            if (any(q < -0.2) || any(q > 1.2)) continue;
            float4 tx = atlas.SampleLevel(g_pointWrap, float3(float2(u, v) / (2.0 * sz) + 0.5, float(layer)), lod);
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

[RootSignature(RC_ROOTSIG)]
float4 TerrainPS(VSOut i) : SV_Target0 {
    ConstantBuffer<FrameConstants> frame = ResourceDescriptorHeap[g_root.frameConstants];
    uint lod = (i.flags >> 1) & 15;
    if (lod != 0) {
        float3 p = frame.cameraFrac.xyz + i.relPos - normalize(i.normal) * 0.01;
        if (FullDetailCovers(frame, frame.cameraBlock.x + int(floor(p.x)), frame.cameraBlock.z + int(floor(p.z)))) discard;
    }
    uint layer = uint(i.uvw.z + 0.5);
    uint mat = (lod == 0) ? LMaterial(frame, layer) : MAT_STANDARD;
    bool clump = (mat == MAT_LEAVES) && i.dist < 48.0 && LEAF_CLUMPS;
    float4 c = SampleBlock(i);
    if (!clump && c.a < 0.5) discard;
    float3 albedo = max(c.rgb, 0.0);

    float3 N = normalize(i.normal);
    float3 V = -normalize(i.relPos);
    uint dim = LDimension(frame);
    float3 cardN = N;
    if (clump) {
        float3 crgb;
        if (!LeafCards(i.worldPos, N, normalize(i.relPos), layer, i.dist, frame.fog.z, crgb, cardN)) discard;
        albedo = crgb * i.tint;
    }
    LLight key = LKeyLight(frame);
    float frameIdx = frame.prevCamDelta.w;
    // Stable per-pixel base pattern (interleaved gradient noise) shifted per frame by golden-ratio sequences: converges quickly
    float seqT = clump ? 0.0 : frameIdx;
    float noise = frac(LIGN(i.position.xy, 0.0) + seqT * 0.61803398875);
    float noise2 = frac(LIGN(i.position.xy + 31.0, 0.0) + seqT * 0.75487766625);
    float t = frame.fog.z;
#if DBG1
    t = 0.0;
#endif

    // ---- Material parameters (per block-texture class) ----
    float rough = 1.0, specW = 0.0, envW = 0.0, metal = 0.0, F0 = 0.04, bump = 0.9, foliage = 0.0, emissive = 0.0;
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
        case MAT_EMISSIVE: bump = 0.3; emissive = 2.6; break;
        default: break;
    }

    // ---- Surface detail: relief normal / procedural grass blades ----
    float3 Nb = N;
    float cavity = 0.0;
    float tip = 0.0;
    if (clump) bump = 0.0;
    if (lod == 0 && bump > 0.0) {
        bump *= 1.0 - smoothstep(8.0, 30.0, i.dist);
        Nb = ReliefNormal(N, i.uvw.xy, layer, bump, cavity);
        albedo *= 1.0 + (cavity - 0.4) * 0.10 * saturate(bump);
    }
    if (mat == MAT_GRASS && lod == 0 && N.y > 0.5) {
        float fade = 1.0 - smoothstep(8.0, 26.0, i.dist);
        if (fade > 0.001) {
            float3 bn;
            float3 bladeCol = GrassBlades(i.worldPos.xz, albedo, t, N, bn, tip);
            albedo = lerp(albedo, bladeCol, fade);
            Nb = normalize(lerp(N, bn, fade));
        }
    }
    if (mat == MAT_LEAVES && lod == 0) {
        // Per-block tint variation and (for the cutout fallback) a rounded normal so every block reads as a puffy bundle of leaves
        float3 cell = floor(i.worldPos - N * 0.5);
        float h1 = LHash21(cell.xz * 1.7 + cell.y * 13.1);
        float h2 = LHash21(cell.zx * 2.3 + cell.y * 5.7 + 3.0);
        albedo *= lerp(0.74, 1.2, h1) * lerp(float3(1, 1, 1), float3(1.14, 1.07, 0.66), h2 * 0.4);
        float3 loc = frac(i.worldPos) - 0.5;
        Nb = clump ? cardN : normalize(lerp(Nb, normalize(loc + N * 0.15), 0.6));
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
    float exposed = smoothstep(0.86, 0.97, i.light.x);
    float rainNow = LWetness(frame) * exposed;                  // wet look: lingers after the rain
    float rainActive = LRainLevel(frame) * exposed;             // splashes only while it actually rains
    float splash = 0.0, dripMask = 0.0;
    if (rainNow > 0.02 && lod == 0 && mat != MAT_EMISSIVE && mat != MAT_PLANT) {
        albedo *= lerp(1.0, (mat == MAT_LEAVES) ? 0.86 : 0.78, rainNow);
        if (N.y > 0.7) {
            float2 rr2 = LRainRipple(i.worldPos.xz * 1.5 + 3.7, t);
            splash = saturate(length(rr2) * 2.4) * rainActive;
        }
#if RAIN_DRIPS
        if (abs(N.y) < 0.5 && (mat == MAT_METAL || mat == MAT_POLISHED || mat == MAT_ICE || mat == MAT_OBSIDIAN)) {
            float4 dr = LRainDrips(i.worldPos, N, t);
            dripMask = dr.w * rainNow;
            Nb = normalize(Nb + dr.xyz * 0.9 * dripMask);
            albedo *= lerp(1.0, 0.7, dripMask);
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
    float skyVis = skyL * skyL;
    float keyVis = smoothstep(0.12, 0.72, skyL);
    float ndl = clump ? abs(dot(Nb, key.dir)) * 0.85 + 0.15 : dot(Nb, key.dir);
    float ndlGeo = dot(N, key.dir);

    float ao = saturate(i.shade / max(FaceShadeOf(N), 0.2));
    ao = lerp(ao, 1.0, 0.15);

    // ---- Shadows and contact AO via inline ray tracing ----
    float3 vis = 1.0;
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
    if (rtOn && ndlGeo > 0.0 && keyVis > 0.01 && dot(key.color, 1.0) > 0.001) {
        float3 lit = 0.0;
        const int kShadowRays = 2;
        [unroll]
        for (int s = 0; s < kShadowRays; s++) {
            float2 xi = frac(float2(noise + 0.5 * float(s) + 0.37, noise2 * 1.618 + 0.5 * float(s)));
            float3 dir = LConeDir(key.dir, key.radius * 1.4, xi);
            lit += LShadowTransmit(frame, P, dir, 96.0, g_root.blockTextures);
        }
        lit /= float(kShadowRays);
        vis = lerp(float3(0.88, 0.88, 0.88), lit, fadeRT);
        vis = lerp(float3(0.06, 0.06, 0.06), float3(1, 1, 1), vis);   // umbra keeps a little scattered sun
    }
#endif
#if RT_GI
    if (rtOn) {
        float2 xi = frac(float2(noise2 + 0.21, noise + 0.77));
        float3 dir = LCosineDir(N, xi);
        float occ = LOcclusionRay(frame, P, dir, 2.8, g_root.blockTextures);
        rtAO = lerp(1.0, 1.0 - 0.62 * occ, fadeRT);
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
    diffuse += albedo * emissive * 1.6;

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
                if (rh.hit) rcol = lerp(env, LShadeHit(rh, frame, key, ambient), fadeRT);
            }
#endif
            spec += rcol * Fe * envW * lerp(0.08, 1.0, skyVis) * rtAO;
        }
    }
#endif

    float3 lit = diffuse + spec;
    lit += splash * LAmbient(float3(0, 1, 0), frame, key) * 0.55;

    float fogV = LVanillaFog(i.dist, frame);
    if (frame.settings.z > 0.5 || frame.fogColor.w > 0.5) {
        lit = LApplyFog(lit, i.dist, normalize(i.relPos), frame, fogV);
    }
    return float4(lit / L_SCENE_K, L_SCENE_A);
}
