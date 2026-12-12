// AT_DEPTH_PASS is a compile-time constant, so in each variant the compiler removes the branches it rules out,
// along with the texture reads they contain.
// It is true in the variants that don't output color: the depth prepass (with or without normal and roughness)
// and shadow passes.
// It is false in the color passes, and in the material and SDF passes, which output the material's albedo and emission
// to bake global illumination.
#if defined(MODE_RENDER_DEPTH) && !defined(MODE_RENDER_MATERIAL) && !defined(MODE_RENDER_SDF)
#define AT_DEPTH_PASS true
#else
#define AT_DEPTH_PASS false
#endif
