// VS Code-style cursor for Ghostty.
//
// Port of VS Code's
//   "editor.cursorSmoothCaretAnimation": "on"
//   "editor.cursorBlinking": "smooth"
// from src/vs/editor/browser/viewParts/viewCursors/viewCursors.{ts,css}.
//
// Requires `cursor-opacity = 0` in the Ghostty config so the native cursor is
// hidden and this shader draws the only visible cursor.

// --- VS Code constants ------------------------------------------------------

// `.cursor-smooth-caret-animation > .cursor { transition: all 80ms; }`
// (CSS default timing function `ease` = cubic-bezier(.25, .1, .25, 1))
const float CARET_DURATION = 0.080;
const vec4  CARET_EASE     = vec4(0.25, 0.10, 0.25, 1.00);

// ViewCursors.BLINK_INTERVAL: solid for 500ms after any cursor change.
const float BLINK_DELAY    = 0.500;
// `animation: monaco-cursor-smooth 0.5s ease-in-out 0s 20 alternate;`
const float BLINK_PERIOD   = 0.500;
const float BLINK_COUNT    = 20.0;
const vec4  BLINK_EASE     = vec4(0.42, 0.00, 0.58, 1.00);

// `.cursor-block-outline-style { border-width: 1px; }`
const float OUTLINE_WIDTH  = 1.0;

// --- Ghost trail (not in VS Code) -------------------------------------------
// Distances are in cursor heights (about one line, or two columns).
const float TRAIL_MIN_JUMP   = 20.0;  // only jumps at least this long
const float TRAIL_MAX_LENGTH = 8.0;   // cap on the visible tail
const float TRAIL_DURATION   = 0.200; // must exceed CARET_DURATION
const float TRAIL_OPACITY    = 0.40;  // faint tail; 0.0 disables it
const float SMEAR_OPACITY    = 0.60;  // extra solidity near the cursor; 0.0 disables it
const float SMEAR_TAPER      = 0.25;  // tail thickness relative to the cursor (1.0 = no taper)

// --- CSS cubic-bezier -------------------------------------------------------

float bezier1D(float t, float a, float b) {
    float u = 1.0 - t;
    return 3.0 * u * u * t * a + 3.0 * u * t * t * b + t * t * t;
}

// Same semantics as CSS cubic-bezier(x1, y1, x2, y2) evaluated at x.
float cubicBezier(float x, vec4 p) {
    float lo = 0.0;
    float hi = 1.0;
    float t = x;
    for (int i = 0; i < 20; i++) {
        t = 0.5 * (lo + hi);
        if (bezier1D(t, p.x, p.z) < x) lo = t; else hi = t;
    }
    return bezier1D(t, p.y, p.w);
}

// --- @keyframes monaco-cursor-smooth ----------------------------------------
//   0%, 20%  { opacity: 1 }
//   60%, 100% { opacity: 0 }
// played `alternate`, 20 iterations, then back to the solid base style.

float smoothBlinkOpacity(float t) {
    if (t < 0.0 || t >= BLINK_PERIOD * BLINK_COUNT) return 1.0;
    float iteration = floor(t / BLINK_PERIOD);
    float f = fract(t / BLINK_PERIOD);
    if (mod(iteration, 2.0) >= 1.0) f = 1.0 - f; // alternate direction
    if (f <= 0.2) return 1.0;
    if (f >= 0.6) return 0.0;
    return 1.0 - cubicBezier((f - 0.2) / 0.4, BLINK_EASE);
}

// --- Geometry ---------------------------------------------------------------

// Ghostty cursor vec4 (left, top, width, height), +Y up
//   -> rect (left, bottom, right, top)
vec4 toRect(vec4 c) {
    return vec4(c.x, c.y - c.w, c.x + c.z, c.y);
}

// Exact fraction of the pixel centred at p that is covered by rect r.
float coverage(vec2 p, vec4 r) {
    vec2 lo = max(p - 0.5, r.xy);
    vec2 hi = min(p + 0.5, r.zw);
    vec2 c = clamp(hi - lo, 0.0, 1.0);
    return c.x * c.y;
}

// Restrict the interval s = (lo, hi) to where a <= s * b.
vec2 clipInterval(vec2 s, float a, float b) {
    if (abs(b) < 1e-4) return a <= 0.0 ? s : vec2(1.0, 0.0);
    if (b > 0.0) s.x = max(s.x, a / b); else s.y = min(s.y, a / b);
    return s;
}

// Opacity at p of a box swept from centre `tail` to centre `head`, growing
// from SMEAR_TAPER to full size: near solid at the head, faint at the tail.
float smearTrail(vec2 p, vec2 tail, vec2 head, vec2 size) {
    vec2 v = head - tail;
    float len = length(v);
    if (len < 0.5) return 0.0;

    vec2 q = p - tail;
    vec2 h0 = 0.5 * size * SMEAR_TAPER; // half size at the tail
    vec2 dh = 0.5 * size - h0;          // growth towards the head

    // |q - s * v| <= h0 + s * dh on both axes
    vec2 s = vec2(0.0, 1.0);
    s = clipInterval(s,  q.x - h0.x,  v.x + dh.x);
    s = clipInterval(s, -q.x - h0.x, -v.x + dh.x);
    s = clipInterval(s,  q.y - h0.y,  v.y + dh.y);
    s = clipInterval(s, -q.y - h0.y, -v.y + dh.y);
    if (s.y <= s.x) return 0.0;

    float edge = clamp((s.y - s.x) * len, 0.0, 1.0);
    return edge * min(TRAIL_OPACITY * s.y + SMEAR_OPACITY * s.y * s.y * s.y, 1.0);
}

vec4 sampleScreen(vec2 p) {
    return texture(iChannel0, p / iResolution.xy);
}

// ---------------------------------------------------------------------------

void mainImage(out vec4 fragColor, in vec2 fragCoord) {
    vec4 base = sampleScreen(fragCoord);
    fragColor = base;

    // VS Code hides its cursor when the editor is unfocused or the cursor is
    // hidden. (Unfocused, Ghostty still draws its own hollow cursor.)
    if (iFocus == 0 || iCursorVisible == 0 || iCurrentCursor.z <= 0.0) return;

    // --- smooth caret: transition all 80ms ease -----------------------------
    // `all` includes colour, so position, size and colour animate together.
    bool hasPrevious = iPreviousCursor.z > 0.0;
    vec4 from = hasPrevious ? iPreviousCursor : iCurrentCursor;
    vec3 fromColor = hasPrevious ? iPreviousCursorColor.rgb : iCurrentCursorColor.rgb;
    float p = clamp((iTime - iTimeCursorChange) / CARET_DURATION, 0.0, 1.0);
    float e = cubicBezier(p, CARET_EASE);
    vec4 animated = mix(from, iCurrentCursor, e);

    vec4 rect = toRect(animated);
    float cov = coverage(fragCoord, rect);
    if (iCurrentCursorStyle == CURSORSTYLE_BLOCK_HOLLOW) {
        cov -= coverage(fragCoord, rect + vec4(OUTLINE_WIDTH, OUTLINE_WIDTH, -OUTLINE_WIDTH, -OUTLINE_WIDTH));
    }

    // --- ghost trail on very big jumps --------------------------------------
    float unit = max(iCurrentCursor.z, iCurrentCursor.w);
    float trailTime = (iTime - iTimeCursorChange) / TRAIL_DURATION;
    if (trailTime < 1.0 && distance(from.xy, iCurrentCursor.xy) >= TRAIL_MIN_JUMP * unit) {
        vec2 tailPos = mix(from.xy, iCurrentCursor.xy, cubicBezier(clamp(trailTime, 0.0, 1.0), CARET_EASE));
        vec2 lag = tailPos - animated.xy;
        lag *= min(1.0, TRAIL_MAX_LENGTH * unit / max(length(lag), 1e-4));

        vec2 head = 0.5 * (rect.xy + rect.zw);
        float trail = 0.0;
        for (int i = 0; i < 4; i++) { // 2x2 samples to smooth slanted edges
            vec2 offset = vec2(float(i % 2), float(i / 2)) * 0.5 - 0.25;
            trail += 0.25 * smearTrail(fragCoord + offset, head + lag, head, animated.zw);
        }
        // Filled cursors are drawn on top; only a hollow one needs a clear inside.
        if (iCurrentCursorStyle == CURSORSTYLE_BLOCK_HOLLOW) trail *= 1.0 - coverage(fragCoord, rect);
        base = mix(base, vec4(mix(fromColor, iCurrentCursorColor.rgb, e), 1.0), trail);
        fragColor = base;
    }

    if (cov <= 0.0) return;

    // --- smooth blink -------------------------------------------------------
    float lastChange = max(iTimeCursorChange, iTimeFocus);
    float opacity = smoothBlinkOpacity(iTime - lastChange - BLINK_DELAY);

    // --- colour -------------------------------------------------------------
    // Per-cell cursor colour (`cursor-color = cell-foreground`), i.e. the
    // colour of the text under the cursor, like `cursor-invert-fg-bg`.
    vec3 cellFg = iCurrentCursorColor.rgb;
    vec3 color = mix(fromColor, cellFg, e);

    // Block cursor carries the destination character inside it, drawn in the
    // cell's background colour (inverted, like `cursor-invert-fg-bg`).
    // Requires `cursor-text = cell-foreground` so the glyph under the hidden
    // native cursor keeps its own colour and can be detected here.
    if (iCurrentCursorStyle == CURSORSTYLE_BLOCK) {
        vec4 dest = toRect(iCurrentCursor);
        vec2 samplePos = vec2(dest.x, dest.w) + (fragCoord - vec2(rect.x, rect.w));
        if (all(greaterThan(samplePos, dest.xy)) && all(lessThan(samplePos, dest.zw))) {
            // Cell background reference: a pixel just inside the cell corner.
            // The screen texture is premultiplied, and the background is
            // translucent (background-opacity), so un-premultiply it to get
            // the opaque cell background colour.
            vec4 cellBg = sampleScreen(vec2(dest.x, dest.w) + vec2(1.0, -1.0));
            vec3 cellBgColor = cellBg.rgb / max(cellBg.a, 1e-4);

            // Glyph coverage: how far this texel lies from the cell background
            // toward the (known) text colour drawn over it.
            vec4 s = sampleScreen(samplePos);
            vec4 axis = vec4(cellFg, 1.0) - cellBg;
            float axisLen2 = dot(axis, axis);
            float glyph = axisLen2 > 1e-3
                ? clamp(dot(s - cellBg, axis) / axisLen2, 0.0, 1.0)
                : smoothstep(0.0, 0.35, distance(s, cellBg));

            color = mix(color, cellBgColor, glyph);
        }
    }

    fragColor = mix(base, vec4(color, 1.0), cov * opacity);
}
