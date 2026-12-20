/// Compile in the app on a worker. HaloLLM owns the bundle's only default.metallib.
nonisolated enum GraphCanvasShaders {
    static let source = """
        #include <metal_stdlib>
        using namespace metal;
        struct Uniforms {
            float4 ink, line;
            float2 size;
            uint selected;
            float stroke;
            uint isPreview, highlight;
        };
        struct Vertex {
            float4 position [[position]];
            float2 local;
            float4 color;
            uint shape [[flat]];
            float stroke;
        };
        float4 graphClip(float2 p, float2 size) {
            return float4(p / size * float2(2, -2) + float2(-1, 1), 0, 1);
        }
        vertex Vertex graphNode(uint v [[vertex_id]], uint id [[instance_id]],
                                constant Uniforms &u [[buffer(0)]], device const float4 *nodes [[buffer(1)]]) {
            float2 p = float2(v % 2, v / 2) * 2 - 1;
            float radius = id == u.selected ? 10 : 6;
            float4 position = graphClip(nodes[id].xy + p * radius, u.size);
            if (nodes[id].w == 0) position = float4(2, 2, 0, 1);
            return {position, p, u.ink, uint(nodes[id].z), u.stroke};
        }
        vertex Vertex graphEdge(uint v [[vertex_id]], uint id [[instance_id]],
                                constant Uniforms &u [[buffer(0)]], device const float4 *nodes [[buffer(1)]],
                                device const uint4 *edges [[buffer(2)]], device const uchar *visible [[buffer(3)]]) {
            uint4 edge = edges[id];
            if (u.isPreview && !visible[id]) return {float4(2, 2, 0, 1), float2(0), u.line, 0, u.stroke};
            float2 a = nodes[edge.x].xy, b = nodes[edge.y].xy;
            float2 delta = b - a;
            float len = length(delta);
            float2 normal = float2(-delta.y, delta.x) / max(0.01f, len);
            bool emphasized = u.highlight && (edge.x == u.selected || edge.y == u.selected);
            float width = (edge.w == 1 ? 0.35f : 0.65f) * u.stroke * (emphasized ? 2.5f : 1.0f);
            float2 p = (v % 2 ? b : a) + normal * (v < 2 ? -width : width);
            return {graphClip(p, u.size), float2(v % 2 ? len : 0, 0), emphasized ? u.ink : u.line, edge.z, u.stroke};
        }
        struct LabelVertex {
            float4 position [[position]];
            float2 uv;
            float4 ink;
        };
        vertex LabelVertex graphLabel(uint v [[vertex_id]], uint id [[instance_id]],
                                      constant Uniforms &u [[buffer(0)]], device const float4 *quads [[buffer(1)]]) {
            float2 corner = float2(v % 2, v / 2);
            float4 frame = quads[id * 2], tile = quads[id * 2 + 1];
            return {graphClip(frame.xy + frame.zw * corner, u.size), tile.xy + tile.zw * corner, u.ink};
        }
        fragment float4 graphCoverage(LabelVertex in [[stage_in]], texture2d<float> atlas [[texture(0)]],
                                      constant float4 &ground [[buffer(0)]]) {
            constexpr sampler pixels(coord::pixel, address::clamp_to_edge, filter::nearest);
            return mix(ground, in.ink, atlas.sample(pixels, in.uv).r);
        }
        fragment float4 graphLine(Vertex in [[stage_in]]) {
            if (in.shape != 0 && fmod(in.local.x, 8.0f) >= 5.0f) discard_fragment();
            return in.color;
        }
        fragment float4 graphShape(Vertex in [[stage_in]]) {
            float2 p = in.local, q = abs(p);
            float distance = length(p) - 0.96f;
            switch (in.shape) {
                case 0: distance = max(max(q.x - 0.72f, q.y - 0.96f), p.x - p.y - 1.13f); break; // Note.
                case 1: case 7:
                    distance = length(float2(max(q.x - 0.44f, 0.0f), q.y)) - 0.52f;
                    if (in.shape == 7) distance = abs(distance + 0.11f) - 0.11f * in.stroke;
                    break;
                case 2: break; // Person.
                case 3: distance = max(q.y, dot(q, float2(0.866f, 0.5f))) - 0.84f; break;
                case 4: distance = max(q.x, q.y) - 0.84f; break;
                case 5: distance = abs(length(p) - 0.8f) - 0.14f * in.stroke; break;
                case 6:
                    distance = min(length(p + float2(0, 0.32f)) - 0.65f,
                                   max(-p.y, q.x + 0.6f * p.y - 0.58f));
                    break;
            }
            if (distance > 0) discard_fragment();
            return in.color;
        }
        """
}
