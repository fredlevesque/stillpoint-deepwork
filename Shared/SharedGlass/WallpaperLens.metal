#include <metal_stdlib>
using namespace metal;

struct LensGeometry {
    float2 size;          // Glass bounds in AppKit points.
    float2 origin;        // Top-left of the glass in display coordinates.
    float2 displaySize;
    float scale;
    float cornerRadius;
    float blurRadius;     // Kernel extent in AppKit points.
    float transmission;
    float saturation;
    float refraction;
    float edgeWidth;
    float rimWidth;
};

vertex float4 lensVertex(uint i [[vertex_id]]) {
    constexpr float2 vertices[] = {{-1,-1}, {3,-1}, {-1,3}};
    return float4(vertices[i], 0, 1);
}

fragment float4 wallpaperLens(float4 pixel [[position]],
                              texture2d<float> wallpaper [[texture(0)]],
                              constant LensGeometry &g [[buffer(0)]]) {
    constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 local = pixel.xy / g.scale;
    float2 centered = local - 0.5 * g.size;
    // A cubic superellipse joins the straight sides with continuous curvature.
    float radius = min(1.5 * g.cornerRadius, min(g.size.x, g.size.y) * 0.5);
    float2 q = abs(centered) - (0.5 * g.size - radius);
    float2 corner = max(q, 0.0);
    float arc = pow(dot(corner * corner, corner), 1.0 / 3.0);
    float2 gradient = arc > 0.001 ? corner * corner / (arc * arc)
                                  : (q.x > q.y ? float2(1,0) : float2(0,1));
    float2 normal = sign(centered) * normalize(gradient);
    float depth = max(0.0, (radius - arc - min(max(q.x, q.y), 0.0)) / length(gradient));

    // The flat interior transmits the registered wallpaper. The curved lip
    // samples farther inward, with a rapidly changing slope in the last few points.
    float bevel = exp(-depth / g.edgeWidth);
    float2 bend = -normal * (g.refraction * bevel);
    float2 uv = (g.origin + local + bend) / g.displaySize;
    // A normalized, separable binomial kernel gives a real image-space blur.
    // It is independent of native material presets and keyboard focus.
    constexpr float weights[] = {1.0/16, 4.0/16, 6.0/16, 4.0/16, 1.0/16};
    float2 step = (g.blurRadius * 0.5 + 0.7 * bevel) / g.displaySize;
    float3 source = float3(0);
    for (int y = -2; y <= 2; ++y) {
        for (int x = -2; x <= 2; ++x) {
            source += wallpaper.sample(linearSampler, uv + float2(x,y) * step).rgb
                * weights[x+2] * weights[y+2];
        }
    }
    float3 reflection = wallpaper.sample(linearSampler, uv - 0.28 * bend / g.displaySize).rgb;
    source = mix(source, reflection, 0.09 * bevel);

    // Attenuate the common luminance more than the opponent-color signal.
    // Neutral wallpaper stays neutral. The hue of a colored wallpaper survives.
    float luminance = dot(source, float3(0.2126, 0.7152, 0.0722));
    float3 transmitted = clamp(g.transmission * (luminance + g.saturation * (source - luminance)),
                               float3(0), float3(1));
    float orientation = abs(dot(normal, normalize(float2(-0.17, -1))));
    // Separate the broad inner reflection from the fine outer highlight.
    // Widths are in points so the bevel retains its thickness on Retina displays.
    float fresnel = (0.05 + 0.37 * orientation) * exp(-depth / g.rimWidth);
    float innerReflection = 0.024 * orientation * exp(-depth / (g.edgeWidth * 0.5));
    float3 light = mix(float3(0.85), source, 0.30);
    return float4(transmitted + light * (fresnel + innerReflection), 1);
}
