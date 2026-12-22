import Metal

/// Negative texture coordinates identify vector decorations in quadFragment.
enum EditorShape: Float {
    case solid = -1, wave = -2, space = -3, tab = -4, folded = -5, expanded = -6
}

/// Coordinates and atlas texels are in backing pixels.
struct EditorQuad {
    let frame: SIMD4<Float>
    let texels: SIMD4<Float>
    let color: SIMD4<Float>
}

final class EditorPipeline {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let state: MTLRenderPipelineState

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        do {
            let library = try device.makeLibrary(source: Self.source, options: nil)
            let pipeline = MTLRenderPipelineDescriptor()
            pipeline.label = "Editor"
            pipeline.vertexFunction = library.makeFunction(name: "quadVertex")
            pipeline.fragmentFunction = library.makeFunction(name: "quadFragment")
            let attachment = pipeline.colorAttachments[0]!
            attachment.pixelFormat = .bgra8Unorm
            attachment.isBlendingEnabled = true
            attachment.sourceRGBBlendFactor = .one
            attachment.sourceAlphaBlendFactor = .one
            attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
            attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            state = try device.makeRenderPipelineState(descriptor: pipeline)
        } catch {
            NSLog("Editor Metal pipeline: %@", error.localizedDescription)
            return nil
        }
    }

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Quad {
        float4 frame;
        float4 texels;
        float4 color;
    };

    struct Vertex {
        float4 position [[position]];
        float2 uv;
        half4 color;
        float height;
        float2 local;
    };

    vertex Vertex quadVertex(uint vertexID [[vertex_id]], uint instanceID [[instance_id]],
                             device const Quad *quads [[buffer(0)]],
                             constant float2 &size [[buffer(1)]]) {
        Quad q = quads[instanceID];
        float2 corner = float2(vertexID & 1u, vertexID >> 1u);
        float2 pixel = q.frame.xy + q.frame.zw * corner;
        float2 ndc = (pixel / size) * float2(2, -2) + float2(-1, 1);
        return {float4(ndc, 0, 1), q.texels.xy + q.texels.zw * corner,
                half4(q.color), q.frame.w, corner - 0.5f};
    }

    float segmentDistance(float2 p, float2 a, float2 b) {
        float2 ab = b - a;
        float amount = saturate(dot(p - a, ab) / dot(ab, ab));
        return length(p - a - ab * amount);
    }

    fragment half4 quadFragment(Vertex in [[stage_in]], texture2d<half, access::read> atlas [[texture(0)]]) {
        if (in.uv.x >= 0.0f) {
            return in.color * atlas.read(uint2(in.uv));
        }
        if (in.uv.x < -2.5f) {
            // Pixel-wide antialiasing for spaces, tab arrows and fold controls.
            float2 p = in.local;
            float d = length(p) - 0.26f;
            if (in.uv.x < -3.5f) {
                bool tab = in.uv.x > -4.5f;
                if (in.uv.x < -5.5f) p = p.yx;
                p.y = abs(p.y);
                float2 tip = float2(tab ? 0.37f : 0.16f, 0);
                float2 base = float2(tab ? 0.08f : -0.16f, 0.30f);
                d = segmentDistance(p, tip, base);
                if (tab) d = min(d, segmentDistance(p, tip, float2(-0.37f, 0)));
                d -= tab ? 0.055f : 0.075f;
            }
            return in.color * half(saturate(0.5f - d * in.height));
        }
        if (in.uv.x < -1.5f) {
            float wave = 0.5f + 0.23f * sin(in.position.x * 3.8f / in.height);
            float weight = 1.0f - smoothstep(0.10f, 0.25f, abs(in.uv.y - wave));
            return in.color * half(weight);
        }
        return in.color;
    }
    """
}
