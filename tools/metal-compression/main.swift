// Measures whether a texture usage costs Apple's lossless framebuffer compression:
// the GPU time of passes that write and then read a full-screen target, with the
// target created plainly, with MTLTextureUsagePixelFormatView, with ShaderWrite,
// and with allowGPUOptimizedContents off (no compression at all, the reference).
//   swiftc -O main.swift -o /tmp/metal-compression && /tmp/metal-compression [format] [rounds]
import Foundation
import Metal

let shaderSource = """
#include <metal_stdlib>
using namespace metal;
struct V { float4 p [[position]]; float2 uv; };
vertex V full(uint i [[vertex_id]], constant float& depth [[buffer(0)]]) {
    float2 c = float2((i << 1) & 2, i & 2);
    V v; v.p = float4(c * 2 - 1, depth, 1); v.uv = c; return v;
}
// Writes a smooth gradient (compresses well, as most of a game's targets do).
fragment float4 paint(V v [[stage_in]]) { return float4(v.uv, 0.5, 1); }
struct DepthOut { float4 c [[color(0)]]; float d [[depth(any)]]; };
// Reads the target back over the whole screen.
fragment float4 readColor(V v [[stage_in]], texture2d<float> t [[texture(0)]]) {
    uint2 p = uint2(v.p.xy); return t.read(p) * 0.5;
}
fragment float4 readDepth(V v [[stage_in]], depth2d<float> t [[texture(0)]]) {
    uint2 p = uint2(v.p.xy); return float4(t.read(p));
}
"""

let device = MTLCreateSystemDefaultDevice()!
let queue = device.makeCommandQueue()!
let library = try! device.makeLibrary(source: shaderSource, options: nil)
let width = 1920, height = 1080
let args = CommandLine.arguments
let formatName = args.count > 1 ? args[1] : "depth32stencil8"
let rounds = args.count > 2 ? Int(args[2])! : 40

let isDepth = formatName.hasPrefix("depth")
let format: MTLPixelFormat = [
    "depth32stencil8": .depth32Float_stencil8, "depth32": .depth32Float,
    "rgba16f": .rgba16Float, "rg11b10f": .rg11b10Float, "rgba8": .rgba8Unorm, "bgra8srgb": .bgra8Unorm_srgb,
][formatName]!

func pipeline(_ fragment: String, color: MTLPixelFormat, depth: MTLPixelFormat) -> MTLRenderPipelineState {
    let d = MTLRenderPipelineDescriptor()
    d.vertexFunction = library.makeFunction(name: "full")
    d.fragmentFunction = library.makeFunction(name: fragment)
    d.colorAttachments[0].pixelFormat = color
    d.depthAttachmentPixelFormat = depth
    if depth == .depth32Float_stencil8 { d.stencilAttachmentPixelFormat = depth }
    return try! device.makeRenderPipelineState(descriptor: d)
}

struct Variant { let name: String; let usage: MTLTextureUsage; let optimized: Bool }
let variants = [
    Variant(name: "plain", usage: [.renderTarget, .shaderRead], optimized: true),
    Variant(name: "pixelFormatView", usage: [.renderTarget, .shaderRead, .pixelFormatView], optimized: true),
    Variant(name: "shaderWrite", usage: [.renderTarget, .shaderRead, .shaderWrite], optimized: true),
    Variant(name: "uncompressed", usage: [.renderTarget, .shaderRead], optimized: false),
]

let scratch: MTLTexture = {
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
    d.usage = [.renderTarget]; d.storageMode = .private
    return device.makeTexture(descriptor: d)!
}()
let writeColor = pipeline("paint", color: isDepth ? .rgba8Unorm : format, depth: isDepth ? format : .invalid)
let readBack = pipeline(isDepth ? "readDepth" : "readColor", color: .rgba8Unorm, depth: .invalid)
let depthState: MTLDepthStencilState = {
    let d = MTLDepthStencilDescriptor(); d.depthCompareFunction = .always; d.isDepthWriteEnabled = true
    return device.makeDepthStencilState(descriptor: d)!
}()

func makeTarget(_ v: Variant) -> MTLTexture {
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
    d.usage = v.usage; d.storageMode = .private; d.allowGPUOptimizedContents = v.optimized
    return device.makeTexture(descriptor: d)!
}
let targets = variants.map(makeTarget)

/// One command buffer of 32 write-then-read passes over `target`: its GPU time.
func run(_ target: MTLTexture) -> Double {
        let cb = queue.makeCommandBuffer()!
        for pass in 0..<32 {
            // Write the target over the whole screen, then read it back over the whole screen.
            let w = MTLRenderPassDescriptor()
            if isDepth {
                w.colorAttachments[0].texture = scratch; w.colorAttachments[0].loadAction = .dontCare; w.colorAttachments[0].storeAction = .dontCare
                w.depthAttachment.texture = target; w.depthAttachment.loadAction = .clear; w.depthAttachment.storeAction = .store
                if format == .depth32Float_stencil8 {
                    w.stencilAttachment.texture = target; w.stencilAttachment.loadAction = .clear; w.stencilAttachment.storeAction = .store
                }
            } else {
                w.colorAttachments[0].texture = target; w.colorAttachments[0].loadAction = .dontCare; w.colorAttachments[0].storeAction = .store
            }
            let e = cb.makeRenderCommandEncoder(descriptor: w)!
            e.setRenderPipelineState(writeColor); e.setDepthStencilState(depthState)
            var depth = Float(pass + 1) / 10
            e.setVertexBytes(&depth, length: 4, index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            e.endEncoding()
            let r = MTLRenderPassDescriptor()
            r.colorAttachments[0].texture = scratch; r.colorAttachments[0].loadAction = .dontCare; r.colorAttachments[0].storeAction = .store
            let re = cb.makeRenderCommandEncoder(descriptor: r)!
            re.setRenderPipelineState(readBack); re.setFragmentTexture(target, index: 0)
            re.setVertexBytes(&depth, length: 4, index: 0)
            re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            re.endEncoding()
        }
        cb.commit(); cb.waitUntilCompleted()
        return (cb.gpuEndTime - cb.gpuStartTime) * 1000
}

print("format \(formatName), \(width)x\(height), 32 write+read passes per command buffer, \(rounds) rounds, variants interleaved")
// Warm the GPU up to its working clock first.
let warmEnd = Date().addingTimeInterval(3)
while Date() < warmEnd { _ = run(targets[0]) }
var results: [[Double]] = Array(repeating: [], count: variants.count)
for round in 0..<rounds {
    // Each round runs every variant once, in an order that rotates, so drift spreads evenly.
    for k in 0..<variants.count { let i = (k + round) % variants.count; results[i].append(run(targets[i])) }
}
for (i, v) in variants.enumerated() {
    let t = results[i].sorted()
    let median = t[t.count / 2], q1 = t[t.count / 4], q3 = t[3 * t.count / 4]
    print(String(format: "%-16@ allocated %9lu bytes  median %.3f ms  quartiles %.3f-%.3f", v.name as NSString, targets[i].allocatedSize, median, q1, q3))
}
