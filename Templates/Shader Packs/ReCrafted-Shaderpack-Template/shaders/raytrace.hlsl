// Optional Native Hardware DXR Tier 1.1 (RayQuery) Compute Pass
// Supported stages: prepare*.hlsl, deferred*.hlsl, raytrace*.hlsl, composite*.hlsl, final.hlsl
// Any stage containing [numthreads(...)] is compiled as cs_6_6 (entry: RaytraceCS or ComputeMain).
#include "pack_config.hlsli"
#include "shaderpack.hlsli"

[RootSignature(RC_ROOTSIG)]
[numthreads(8, 8, 1)]
void RaytraceCS(uint3 tid : SV_DispatchThreadID) {
    uint w = (uint)g_comp.outW;
    uint h = (uint)g_comp.outH;
    if (tid.x >= w || tid.y >= h) return;

    float2 uv = (float2(tid.xy) + 0.5) * float2(g_comp.invW, g_comp.invH);
    float4 col = SampleColortex(g_comp.inTex, uv);
    float depth = SampleDepth(uv);

    if (depth > 0.0001 && HasHardwareRT()) {
        ConstantBuffer<FrameConstants> frame = ResourceDescriptorHeap[g_comp.frameIdx];
        float3 relPos = ReconstructRelPos(uv, depth, frame);
        float3 normal = ReconstructNormalFromDepth(uv, frame);
        float3 sunDir = normalize(frame.sun.xyz);
        if (sunDir.y > 0.0 && dot(normal, sunDir) > 0.02) {
            if (TraceHardwareShadowRay(relPos + normal * 0.03, sunDir, 0.02, 64.0)) {
                col.rgb *= 0.45;
            }
        }
    }

    StoreComputeOutput(tid.xy, col);
}
