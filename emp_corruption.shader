shader_type canvas_item;

// EMP drone signal corruption — H.475 codec failure simulation.
// Applied to a full-screen ColorRect at CanvasLayer 5 (below HUD layer 6).
// Samples SCREEN_TEXTURE (live game world); HUD passes through unaffected above.

uniform float emp_strength : hint_range(0.0, 1.0) = 0.0;  // corruption intensity
uniform float t            = 0.0;                          // shader time (seconds)


float hash1(float p) {
    return fract(sin(p * 127.1) * 43758.5453);
}

float hash2d(vec2 p) {
    p  = fract(p * vec2(234.34, 435.345));
    p += dot(p, p + vec2(34.23));
    return fract(p.x * p.y);
}


void fragment() {
    if (emp_strength <= 0.001) {
        // No EMP: fully transparent — game renders normally below.
        COLOR = vec4(0.0, 0.0, 0.0, 0.0);
    } else {
        float s     = emp_strength;
        float frame = floor(t * 24.0);   // quantised to 24 fps codec frame rate

        // Per-frame irregularity: at low s most frames are nearly clean.
        // The pow exponent shrinks as s rises, making corruption more consistent.
        float frameCorr = pow(hash1(frame * 17.3 + 2.1), max(0.2, 2.5 - s * 2.5));
        float effS      = s * mix(frameCorr, 1.0, s * s);

        vec2 uv = SCREEN_UV;
        vec2 px = SCREEN_PIXEL_SIZE;   // 1 pixel in UV space


        // ── HORIZONTAL SLICE DISPLACEMENT ──────────────────────────────────────
        // 8-pixel-tall slice groups shift sideways on sync loss.
        float sliceIdx    = floor(uv.y / (8.0 * px.y));
        float sliceActive = step(1.0 - effS * 0.65, hash1(sliceIdx * 3.7 + frame * 5.1));
        uv.x = clamp(
            uv.x + (hash1(sliceIdx + frame * 2.3) - 0.5) * effS * 0.28 * sliceActive,
            0.0, 1.0
        );


        // ── MULTI-SCALE MACROBLOCK CORRUPTION ──────────────────────────────────
        // Three codec block scales. Small blocks are common; larger ones are rare.
        vec2 sb = floor(uv / (16.0 * px));   // 16 px — common small corruption
        vec2 mb = floor(uv / (32.0 * px));   // 32 px — moderate
        vec2 lb = floor(uv / (64.0 * px));   // 64 px — rare large region failure

        float sCorrupt  = step(1.0 - effS * 0.45, hash2d(sb + vec2(frame)));
        float mCorrupt  = step(1.0 - effS * 0.22, hash2d(mb + vec2(frame * 0.7)));
        float lCorrupt  = step(1.0 - effS * 0.06, hash2d(lb + vec2(frame * 0.35)));
        float anyCorrupt = clamp(sCorrupt + mCorrupt + lCorrupt, 0.0, 1.0);


        // ── P-FRAME MOTION VECTOR ──────────────────────────────────────────────
        // Simulates the decoder using a wrong reference block from another frame.
        // Horizontal-biased: inter-frame motion prediction is mostly horizontal.
        float dMag = mix(
            mix(0.02, 0.05, min(mCorrupt + lCorrupt, 1.0)),
            0.12,
            lCorrupt
        ) * effS;

        vec2 mv = vec2(
            (hash2d(mb + vec2(frame * 1.7, 3.0)) - 0.5) * 2.0,   // full horizontal range
            (hash2d(mb + vec2(frame * 0.9, 7.1)) - 0.5) * 0.5    // limited vertical
        ) * dMag;

        // cuv = wrong-reference UV this corrupted block samples from
        vec2 cuv  = clamp(uv + mv * anyCorrupt, vec2(0.0), vec2(1.0));
        vec4 feed = texture(SCREEN_TEXTURE, cuv);


        // ── CHROMA CHANNEL SEPARATION ──────────────────────────────────────────
        // R and B sampled from offset positions; G stays with the displaced block.
        // Produces colour fringing from the actual image, not fake fills.
        float cs = effS * 0.016;
        float rv = texture(SCREEN_TEXTURE, vec2(clamp(cuv.x + cs,        0.0, 1.0), cuv.y)).r;
        float bv = texture(SCREEN_TEXTURE, vec2(clamp(cuv.x - cs * 0.6, 0.0, 1.0), cuv.y)).b;
        vec3 col = vec3(rv, feed.g, bv);


        // ── HDR BRIGHTNESS / RECONSTRUCTION ERROR ──────────────────────────────
        // Some corrupted blocks get wrong brightness: under- or over-exposed.
        float brightActive = step(1.0 - effS * 0.45, hash2d(mb + vec2(frame * 2.7, 3.0)))
                           * anyCorrupt;
        col = clamp(
            mix(col, col * mix(0.1, 2.5, hash2d(mb + vec2(frame * 0.9))), brightActive),
            0.0, 1.0
        );


        // ── MISSING-DATA BLOCKS ────────────────────────────────────────────────
        // Decoder uses data from a displaced nearby block as best-effort reconstruction.
        // Colour derives from the source image, not a fixed placeholder.
        float trueDrop = step(1.0 - effS * effS * 0.5, hash2d(mb + vec2(frame * 3.1, 7.0)));
        vec2 dropDisplace = (hash2d(mb + vec2(frame * 0.3, 5.0)) - vec2(0.5)) * vec2(0.20, 0.08);
        vec3 dropSample   = texture(SCREEN_TEXTURE, clamp(uv + dropDisplace, vec2(0.0), vec2(1.0))).rgb;
        // Apply a luminance shift to the displaced sample (decoder reconstruction error).
        float dropBright  = mix(0.30, 1.40, hash2d(mb + vec2(frame * 2.3, 1.0)));
        dropSample        = clamp(dropSample * dropBright, 0.0, 1.0);
        // At extreme effS only, a small fraction of blocks are complete data loss (near-black).
        float dataLoss    = step(0.94, hash2d(mb + vec2(frame * 1.7, 2.0))) * effS * effS;
        vec3 dropColor    = mix(dropSample, vec3(0.0), dataLoss);
        col = mix(col, dropColor, trueDrop);


        // ── SIGNAL LOSS ────────────────────────────────────────────────────────
        // Feed collapse is handled by the GDScript state machine, not this shader.

        COLOR = vec4(col, 1.0);
    }
}
