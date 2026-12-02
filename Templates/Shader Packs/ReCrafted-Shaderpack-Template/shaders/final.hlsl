#include "pack_config.hlsli"
#include "shaderpack.hlsli"
#include "lib/helpers.hlsli"

[RootSignature(RC_ROOTSIG)]
float4 FinalPS(CompositeVSOut i) : SV_Target0 {
    float3 col = SampleColortex(g_comp.inTex, i.uv).rgb;
#if ENABLE_TINT
    col *= float3(1.04, 1.00, 0.94);
#endif
    return float4(ApplyTemplateGrade(col, float(EXPOSURE)), 1.0);
}
