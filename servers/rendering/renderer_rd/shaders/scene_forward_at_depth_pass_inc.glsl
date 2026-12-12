// AT_DEPTH_PASS is a compile-time constant, so in each variant the compiler removes the branches it rules out,
// along with the texture reads they contain.
// It is true in the depth prepass (including its normal-roughness and VoxelGI variants) and in shadow passes.
// It is false in the color, motion vector, material and SDF passes.
// The normal-roughness prepass still writes NORMAL, NORMAL_MAP and ROUGHNESS, so shaders should only skip work
// that doesn't affect those, alpha or vertex positions, such as albedo, emission or specular.
#if defined(MODE_RENDER_DEPTH) && !defined(MODE_RENDER_MATERIAL) && !defined(MODE_RENDER_SDF)
#define AT_DEPTH_PASS true
#else
#define AT_DEPTH_PASS false
#endif
