// Times a run of small Metal render passes on this Mac's GPU, pass by pass, and
// reports where the GPU sits idle between two of them. See README.md.
//
//   probe [passes] [runs]            (default 200 passes, 20 runs)
//
// The environment chooses what the passes share:
//   TARGETS=n      the passes render to n textures in turn (default: one each)
//   DEPTH=1        every pass also loads and stores the same depth texture
//   CHAIN=1        every pass samples the texture the pass before rendered to
//   COMMIT=n       commit a command buffer every n passes (default: one for all)
//   HOLD=1         with COMMIT: commit them when all are encoded, the last first
//   SAMPLED=0      take no timestamps; only the GPU time of the whole run
//   GAP=us         the idle time that counts as a gap (default 300)
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

static int setting(const char* name, int fallback) {
    const char* value = getenv(name);
    return value && value[0] ? atoi(value) : fallback;
}

static NSString* const kShaders =
    @"#include <metal_stdlib>\n"
     "using namespace metal;\n"
     "vertex float4 v(uint i [[vertex_id]]) {\n"
     "    float2 p[3] = {float2(-1, -1), float2(3, -1), float2(-1, 3)};\n"
     "    return float4(p[i], 0.5, 1);\n"
     "}\n"
     "fragment float4 f(texture2d<float> t [[texture(0)]]) { return t.read(uint2(0, 0)); }\n";

int main(int argc, char** argv) {
    @autoreleasepool {
        int passes = argc > 1 ? atoi(argv[1]) : 200;
        int runs = argc > 2 ? atoi(argv[2]) : 20;
        if (passes < 2 || passes > 4096 || runs < 1) {
            fprintf(stderr, "usage: probe [passes 2..4096] [runs]\n");
            return 2;
        }
        int targets = setting("TARGETS", passes);
        int depth = setting("DEPTH", 0), chain = setting("CHAIN", 0);
        int commitEvery = setting("COMMIT", 0), sampled = setting("SAMPLED", 1);
        int hold = setting("HOLD", 0);
        int gapMicros = setting("GAP", 300);
        if (targets < 1 || targets > passes) { targets = passes; }

        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device) { fprintf(stderr, "probe: no Metal device\n"); return 1; }
        id<MTLCommandQueue> queue = [device newCommandQueue];

        MTLTextureDescriptor* colour =
            [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                               width:64 height:64 mipmapped:NO];
        colour.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        colour.storageMode = MTLStorageModePrivate;
        NSMutableArray<id<MTLTexture>>* target = [NSMutableArray array];
        NSMutableArray<id<MTLTexture>>* source = [NSMutableArray array];
        for (int i = 0; i < targets; i++) { [target addObject:[device newTextureWithDescriptor:colour]]; }
        for (int i = 0; i < passes; i++) { [source addObject:[device newTextureWithDescriptor:colour]]; }
        MTLTextureDescriptor* depthDesc =
            [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float
                                                               width:64 height:64 mipmapped:NO];
        depthDesc.usage = MTLTextureUsageRenderTarget;
        depthDesc.storageMode = MTLStorageModePrivate;
        id<MTLTexture> depthTexture = [device newTextureWithDescriptor:depthDesc];

        NSError* error = nil;
        id<MTLLibrary> library = [device newLibraryWithSource:kShaders options:nil error:&error];
        if (!library) { fprintf(stderr, "probe: %s\n", error.localizedDescription.UTF8String); return 1; }
        MTLRenderPipelineDescriptor* pipelineDesc = [MTLRenderPipelineDescriptor new];
        pipelineDesc.vertexFunction = [library newFunctionWithName:@"v"];
        pipelineDesc.fragmentFunction = [library newFunctionWithName:@"f"];
        pipelineDesc.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
        if (depth) { pipelineDesc.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float; }
        id<MTLRenderPipelineState> pipeline =
            [device newRenderPipelineStateWithDescriptor:pipelineDesc error:&error];
        if (!pipeline) { fprintf(stderr, "probe: %s\n", error.localizedDescription.UTF8String); return 1; }

        id<MTLCounterSampleBuffer> samples = nil;
        if (sampled) {
            id<MTLCounterSet> timestamps = nil;
            for (id<MTLCounterSet> set in device.counterSets) {
                if ([set.name isEqualToString:MTLCommonCounterSetTimestamp]) { timestamps = set; }
            }
            if (!timestamps || ![device supportsCounterSampling:MTLCounterSamplingPointAtStageBoundary]) {
                fprintf(stderr, "probe: this GPU gives no timestamps at stage boundaries; SAMPLED=0\n");
                return 1;
            }
            MTLCounterSampleBufferDescriptor* samplesDesc = [MTLCounterSampleBufferDescriptor new];
            samplesDesc.counterSet = timestamps;
            samplesDesc.storageMode = MTLStorageModeShared;
            samplesDesc.sampleCount = 4 * passes;
            samples = [device newCounterSampleBufferWithDescriptor:samplesDesc error:&error];
            if (!samples) { fprintf(stderr, "probe: %s\n", error.localizedDescription.UTF8String); return 1; }
        }

        int* gapCount = calloc(passes, sizeof(int));
        double* gapSum = calloc(passes, sizeof(double));
        double spanSum = 0, idleSum = 0;
        const int warmUp = 3;
        for (int run = 0; run < runs + warmUp; run++) {
            @autoreleasepool {
                id<MTLCommandBuffer> buffer = nil, first = nil;
                NSMutableArray<id<MTLCommandBuffer>>* held = [NSMutableArray array];
                for (int i = 0; i < passes; i++) {
                    if (!buffer) {
                        buffer = [queue commandBuffer];
                        // Enqueued, the buffers run in this order whatever order they are committed in.
                        if (hold) { [buffer enqueue]; }
                        if (!first) { first = buffer; }
                    }
                    MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
                    pass.colorAttachments[0].texture = target[i % targets];
                    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
                    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
                    if (depth) {
                        pass.depthAttachment.texture = depthTexture;
                        pass.depthAttachment.loadAction = MTLLoadActionLoad;
                        pass.depthAttachment.storeAction = MTLStoreActionStore;
                    }
                    if (samples) {
                        MTLRenderPassSampleBufferAttachmentDescriptor* at = pass.sampleBufferAttachments[0];
                        at.sampleBuffer = samples;
                        at.startOfVertexSampleIndex = 4 * i;
                        at.endOfVertexSampleIndex = 4 * i + 1;
                        at.startOfFragmentSampleIndex = 4 * i + 2;
                        at.endOfFragmentSampleIndex = 4 * i + 3;
                    }
                    id<MTLRenderCommandEncoder> encoder = [buffer renderCommandEncoderWithDescriptor:pass];
                    [encoder setRenderPipelineState:pipeline];
                    [encoder setFragmentTexture:(chain && i > 0) ? target[(i - 1) % targets] : source[i]
                                        atIndex:0];
                    [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
                    [encoder endEncoding];
                    if (commitEvery > 0 && (i + 1) % commitEvery == 0 && i + 1 < passes) {
                        if (hold) { [held addObject:buffer]; } else { [buffer commit]; }
                        buffer = nil;
                    }
                }
                [buffer commit];
                // None starts while one enqueued ahead of it is uncommitted: the GPU has all of them at once.
                for (NSInteger h = (NSInteger)held.count - 1; h >= 0; h--) { [held[h] commit]; }
                [buffer waitUntilCompleted];
                if (run < warmUp) { continue; }
                spanSum += (buffer.GPUEndTime - first.GPUStartTime) * 1e6;
                if (!samples) { continue; }
                NSData* resolved = [samples resolveCounterRange:NSMakeRange(0, 4 * passes)];
                const MTLCounterResultTimestamp* at = resolved.bytes;
                // A gap: a pass whose vertex stage starts long after every earlier stage has ended.
                uint64_t busyUntil = at[3].timestamp;
                for (int i = 1; i < passes; i++) {
                    uint64_t start = at[4 * i].timestamp, end = at[4 * i + 3].timestamp;
                    if (start > busyUntil && start - busyUntil > (uint64_t)gapMicros * 1000) {
                        gapCount[i]++;
                        gapSum[i] += (start - busyUntil) / 1e3;
                        idleSum += (start - busyUntil) / 1e3;
                    }
                    if (end > busyUntil) { busyUntil = end; }
                }
            }
        }

        printf("%d passes, %d runs: GPU time %.0f us a run", passes, runs, spanSum / runs);
        if (samples) { printf(", %.0f us of it in gaps over %d us", idleSum / runs, gapMicros); }
        printf("\n");
        for (int i = 0; i < passes; i++) {
            if (gapCount[i] * 4 >= runs) {
                printf("  before pass %d: idle %.0f us, in %d of %d runs\n",
                       i, gapSum[i] / gapCount[i], gapCount[i], runs);
            }
        }
        free(gapCount);
        free(gapSum);
    }
    return 0;
}
