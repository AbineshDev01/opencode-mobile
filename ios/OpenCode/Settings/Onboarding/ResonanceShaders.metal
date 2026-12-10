#include <metal_stdlib>
using namespace metal;

// The resonance onboarding's needle field (design: `field.wgsl`): one needle
// per lattice cell, lit by the shells around the pairing source and the
// computer, a resting finger, the ripples and wake a touch leaves, the
// connected pulse and the error swell. Every quantity but the needle's own
// coverage depends only on its cell, so `resonanceCells` computes a cell per
// thread and `resonanceFragment` draws the ground, the mark and its own
// cell's needle. `ResonanceField.swift` mirrors `ResonanceUniforms` byte for
// byte and springs every value; this only draws. Premultiplied output over
// the page's background or the camera; the vertex stage is `dotScopeVertex`.

struct ResonanceUniforms {
  float4 res;     // drawable width px, height px, k (px per pt), time (s)
  float4 mark;    // mc.x, mc.y (pt), mu (pt), dark 0…1
  float4 st;      // weights: idle, pairing, connected, error
  float4 ev;      // seconds since pairing, connected, error began; w = pairing progress
  float4 ph;      // phases: mark wave, computer wave, slow breath; w = lock
  float4 sb;      // source half extents x, y (pt), lattice pitch s (pt), mark visibility
  float4 pb;      // computer x, y (pt), overlay amount (1 = drawn over the camera), computer presence
  float4 mask;    // field radius, top edge, bottom edge (pt); w unused
  float4 touch;   // finger x, y (pt), press, viewfinder half extent (pt, 0 when none)
  float4 grid;    // cell columns, rows, origin x, y (in cells) (new): buffer cell (i, j) is
                  // lattice cell cid = float2(i, j) - origin
  float4 look;    // x: high contrast 0/1 (new), yzw unused
  float4 rip[4];  // ripple x, y, age (s), amplitude
  float4 tp[24];  // wake samples: x, y, weight * (cos 2a, sin 2a)
};

struct ResonanceCell {
  float4 needle; // td.x, td.y (unit direction), hl (half length, pt), rad (radius, pt)
  float4 light;  // al (alpha incl. mask and moat), e (energy after sat), warm (0…1), unused
};

constant float RESONANCE_TAU = 6.2831853;

static float resonanceSat(float x) { return clamp(x, 0.0, 1.0); }

static uint resonancePcg(uint v) {
  uint s = v * 747796405u + 2891336453u;
  uint w = ((s >> ((s >> 28u) + 4u)) ^ s) * 277803737u;
  return (w >> 22u) ^ w;
}

static float resonanceHi2(int2 c) {
  return float(resonancePcg(as_type<uint>(c.x) + resonancePcg(as_type<uint>(c.y)))) / 4294967295.0;
}

static float resonanceVnoise(float2 p) {
  float2 i = floor(p);
  float2 f = p - i;
  float2 w = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
  int2 c = int2(i);
  return mix(mix(resonanceHi2(c), resonanceHi2(c + int2(1, 0)), w.x),
             mix(resonanceHi2(c + int2(0, 1)), resonanceHi2(c + int2(1, 1)), w.x), w.y);
}

// Interleaved gradient noise summed to a triangular distribution: one 8-bit step of dither.
static float resonanceIgn(float2 p) {
  return fract(52.9829189 * fract(dot(p, float2(0.06711056, 0.00583715))));
}
static float3 resonanceDither(float2 p) {
  return float3((resonanceIgn(p) + resonanceIgn(p + float2(47.0, 17.0)) - 1.0) / 255.0);
}

static float resonanceSdBox(float2 p, float2 b) {
  float2 d = abs(p) - b;
  return length(max(d, float2(0.0))) + min(max(d.x, d.y), 0.0);
}

static float2 resonanceCis(float a) { return float2(cos(a), sin(a)); }
// A direction as a line rather than an arrow, so opposite directions agree instead of cancelling.
static float2 resonanceDbl(float2 g) { return float2(g.x * g.x - g.y * g.y, 2.0 * g.x * g.y); }

// Distance from the source in points. Close in, the shells are superellipses that hug the source;
// further out they relax into circles. Nothing in it is ever flat, so the needles never line up into a box.
static float resonanceShell(constant ResonanceUniforms &u, float2 q) {
  float2 b = u.sb.xy;
  float2 a = abs(q) / b;
  float2 a3 = a * a * a;
  float dS = (pow(a3.x + a3.y, 1.0 / 3.0) - 1.0) * min(b.x, b.y);
  float dC = length(q) - 0.54 * (b.x + b.y);
  return mix(dS, dC, smoothstep(-14.0, 40.0, dC));
}

static float3 resonancePaper(constant ResonanceUniforms &u) {
  return mix(float3(0.9647, 0.9647, 0.9569), float3(0.0), u.mark.w);
}
static float3 resonanceInk(constant ResonanceUniforms &u) {
  return mix(float3(0.067, 0.067, 0.075), float3(0.97, 0.97, 0.98), u.mark.w);
}
static float3 resonanceEmber(constant ResonanceUniforms &u) {
  return mix(float3(0.72, 0.24, 0.14), float3(0.87, 0.35, 0.23), u.mark.w);
}

// The OpenCode mark in units of mu, exactly as opencode-app-mark.svg draws it:
// a 4x5 frame with a 2x3 opening and a 2x2 block seated in the bottom of the opening.
static float3 resonanceMarkOver(constant ResonanceUniforms &u, float3 colIn, float2 p, float kk) {
  float3 col = colIn;
  float wp = resonanceSat(u.st.y), wc = resonanceSat(u.st.z), we = resonanceSat(u.st.w);
  float vis = u.sb.w;
  float uu = u.mark.z * (1.0 + 0.03 * wc * exp(-u.ev.y * 6.0) * sin(u.ev.y * 15.0));
  float2 q = p - u.mark.xy - float2(we * 3.0 * exp(-u.ev.z * 7.0) * sin(u.ev.z * 36.0), 0.0);
  float od = resonanceSdBox(q, float2(2.0 * uu, 2.5 * uu));
  float hd = resonanceSdBox(q, float2(uu, 1.5 * uu));
  float fd = max(od, -hd);
  float2 bq = q - float2(0.0, 0.5 * uu);
  float bd = resonanceSdBox(bq, float2(uu));
  float away = max(od, 0.0);

  // Light the block throws once it is lit, and the low glow of a failure.
  float flash = exp(-u.ev.y * 1.4);
  float bloom = wc * (0.085 + 0.2 * flash) * exp(-away / (1.5 * uu));
  col = mix(col, mix(float3(1.0), float3(0.92, 0.93, 1.0), u.mark.w), resonanceSat(bloom) * vis);
  col = mix(col, resonanceEmber(u), we * 0.12 * exp(-away / (1.3 * uu)) * vis);
  // The frame is bright enough to lift the black right beside it.
  col += float3(0.05, 0.05, 0.056) * exp(-away / 7.0) * u.mark.w * vis;

  float ty = resonanceSat(q.y / (5.0 * uu) + 0.5);
  float3 frame = mix(mix(float3(0.118, 0.118, 0.129), float3(0.067, 0.067, 0.075), ty),
                     mix(float3(0.972, 0.972, 0.98), float3(0.875, 0.875, 0.9), ty), u.mark.w);
  float hair = resonanceSat(0.5 - (q.y + 2.5 * uu - 0.5) * kk);
  frame = mix(frame, mix(float3(0.30, 0.30, 0.33), float3(1.0), u.mark.w), hair);
  // Once the block is lit the frame steps back a little, so the block is the brightest thing on screen.
  frame = mix(frame, mix(float3(0.26, 0.26, 0.28), float3(0.70, 0.70, 0.73), u.mark.w), wc * 0.6);

  // The block: matte and barely breathing at rest, breathing uniformly in silver while pairing, lit once connected.
  float3 rest = mix(float3(0.80, 0.80, 0.81), float3(0.30, 0.30, 0.315), u.mark.w) * (1.0 + 0.05 * sin(u.ph.z));
  float3 silver = mix(float3(0.42, 0.42, 0.44), float3(0.72, 0.72, 0.75), u.mark.w);
  float pbreath = 0.48 + 0.42 * (0.5 + 0.5 * sin(u.ph.x * 1.1));
  float3 litC = mix(float3(0.067, 0.067, 0.075), float3(1.0), u.mark.w);
  float3 block = mix(rest, silver, wp * pbreath);
  block = mix(block, litC, wc);
  block = mix(block, resonanceEmber(u) * (0.94 + 0.06 * sin(u.ph.z * 1.6)), we);
  col = mix(col, block, resonanceSat(0.5 - bd * kk) * vis);
  col = mix(col, frame, resonanceSat(0.5 - fd * kk) * vis);
  return col;
}

kernel void resonanceCells(constant ResonanceUniforms &u [[buffer(0)]],
                           device ResonanceCell *cells [[buffer(1)]],
                           uint2 gid [[thread_position_in_grid]]) {
  uint cols = uint(u.grid.x), rows = uint(u.grid.y);
  if (gid.x >= cols || gid.y >= rows) return;
  uint idx = gid.y * cols + gid.x;
  float time = u.res.w;
  float s = u.sb.z;
  float wi = max(u.st.x, 0.0), wp = max(u.st.y, 0.0), wc = max(u.st.z, 0.0), we = max(u.st.w, 0.0);
  float tc = u.ev.y;
  float te = u.ev.z;
  float lock = u.ph.w;

  float2 cid = float2(gid) - u.grid.zw;
  float2 q = (cid + 0.5) * s;
  float2 c = q + u.mark.xy;

  // Where the field is allowed to live: around the source, clear of the status bar and of the text below.
  float mr = length((c - u.mark.xy) * float2(1.0, 0.96));
  float mrad = 1.0 - smoothstep(u.mask.x * 0.40, u.mask.x, mr);
  float mtop = smoothstep(u.mask.y, u.mask.y + 84.0, c.y);
  float mbot = 1.0 - smoothstep(u.mask.z - 120.0, u.mask.z, c.y);
  float band = mtop * mtop * mbot * mbot;
  if (band < 0.004) {
    cells[idx] = ResonanceCell{float4(0.0), float4(0.0)};
    return;
  }

  float D = resonanceShell(u, q);
  float2 ex = float2(1.5, 0.0);
  float2 gr = float2(resonanceShell(u, q + ex) - resonanceShell(u, q - ex),
                     resonanceShell(u, q + ex.yx) - resonanceShell(u, q - ex.yx));
  float2 gA = gr / max(length(gr), 0.0001);
  float dp = max(D, 0.0);
  float fall = 1.0 / (1.0 + dp / 230.0);
  float kap = RESONANCE_TAU / (10.0 * s);

  // The mark: a travelling wave. On Idle, stretch the wavelength and gently warp the phase
  // with slow organic drift + soft asymmetric light so it reads as living resonance, not stark bullseye rings.
  float az = atan2(q.y, q.x);
  float pnoise = resonanceVnoise(c / 138.0 + float2(time * 0.045, -time * 0.032)) - 0.5;
  float lobe = 0.55 * sin(az * 2.0 - time * 0.26) + 0.32 * cos(az * 3.0 + time * 0.19);
  float dI = D * 0.62 + wi * (pnoise * 28.0 + lobe * 11.0 * smoothstep(14.0, 90.0, dp));
  float dUse = mix(D, dI, wi);
  float breath = 0.42 + 0.92 * resonanceVnoise(c / 132.0 + float2(time * 0.055, -time * 0.04));
  float asym = mix(1.0, 0.62 + 0.52 * (0.5 + 0.5 * sin(az - time * 0.22 + pnoise * 2.4)), wi * smoothstep(12.0, 85.0, dp));
  float aA = (0.88 * wi * breath * asym + wp * (0.66 + 0.30 * lock)) * fall;
  float2 z = aA * (resonanceCis(kap * dUse - u.ph.x)
    + mix(0.30, 0.42, wi) * resonanceCis(kap * 1.48 * dUse - u.ph.x * 1.29 + 1.9 + pnoise * 1.8 * wi));
  float2 T = -aA * aA * resonanceDbl(gA);
  float W = aA * aA;

  // The computer: a second source off the top corner. Its wave sweeps in when pairing starts.
  float2 rB = c - u.pb.xy;
  float dB = length(rB);
  float enter = smoothstep(0.0, 110.0, 60.0 + 520.0 * u.ev.x - dB);
  float aB = wp * u.pb.w * enter * (1.0 - 0.45 * lock) * 0.95 / (1.0 + dB / 460.0);
  z += aB * resonanceCis(kap * dB - u.ph.y);
  T -= aB * aB * resonanceDbl(rB / max(dB, 1.0));
  W += aB * aB;

  // A finger resting on the glass.
  float2 rC = c - u.touch.xy;
  float dC = length(rC);
  float aC = u.touch.z * 1.1 * exp(-dC * dC / (60.0 * 60.0));
  float lift = aC;
  float ring = 0.0;
  z += aC * resonanceCis(kap * 1.5 * dC - time * 5.0);
  T -= aC * aC * resonanceDbl(rC / max(dC, 1.0));
  W += aC * aC;

  // Ripples left where it touched down and where it let go: a front with a damped train behind it.
  for (int i = 0; i < 4; i++) {
    float4 r = u.rip[i];
    if (r.w < 0.002) continue;
    float2 v = c - r.xy;
    float d = length(v);
    float behind = 14.0 + 190.0 * r.z - d;
    float a = 1.5 * r.w * exp(-1.05 * r.z) * smoothstep(-22.0, 8.0, behind) * exp(-max(behind, 0.0) / 84.0);
    lift += a;
    float lead = (behind - 5.0) / 12.0;
    ring += a * exp(-lead * lead);
    z += a * resonanceCis(kap * 1.25 * behind);
    T -= a * a * resonanceDbl(v / max(d, 1.0));
    W += a * a;
  }

  // The wake of a drag: needles comb along the stroke and relax back.
  float wk = 0.0;
  float2 Tw = float2(0.0);
  for (int i = 0; i < 24; i++) {
    float4 t = u.tp[i];
    float w = length(t.zw);
    if (w < 0.002) continue;
    float2 v = c - t.xy;
    float f = exp(-dot(v, v) / (38.0 * 38.0));
    Tw += t.zw * f;
    wk += w * f;
  }
  wk = 1.0 - exp(-wk * 0.5);
  T += 2.4 * wk * Tw / max(length(Tw), 0.0001);
  W += 2.4 * wk;
  // Touch wakes the lattice wherever it lands in the band, even out where the field has faded.
  float M = band * max(mrad, resonanceSat(lift + wk) * 0.92);

  float env = length(z);
  float crestX = 0.5 + 0.5 * z.x / (env + 0.0001);
  float crest = mix(pow(crestX, 1.5), 0.18 + 0.82 * pow(crestX, 1.35), wi);
  float e = env * crest * 1.06 + wk * 0.78 + ring * 0.8;

  // Connected: one pulse runs outward and leaves every needle resting on its shell.
  float Rc = 460.0 * tc - 10.0;
  float settled = wc * smoothstep(24.0, 170.0, Rc - dp);
  float fr = (dp - Rc) / 15.0;
  float front = resonanceSat(wc * 1.6) * exp(-fr * fr) * exp(-tc * 0.9) * 1.2;
  float calm = (0.56 + 0.10 * cos(kap * 0.5 * D) * cos(u.ph.z)) / (1.0 + dp / 190.0);
  e += settled * calm + front;

  // Error: one damped swell, then the field sits low and slightly out of true.
  float swell = exp(-te * 1.5) * pow(0.5 + 0.5 * cos(kap * 0.8 * D - 6.0 * te), 2.0);
  float low = 0.25 + 0.11 * resonanceVnoise(c / 64.0 + float2(3.7, 9.1));
  e += we * fall * (low + 0.8 * swell);

  float wS = settled + front + we * 0.4 + 0.02;
  T -= wS * resonanceDbl(gA);
  W += wS;

  float coh = resonanceSat(length(T) / W);
  float ang = 0.5 * atan2(T.y, T.x);
  ang += (resonanceVnoise(c / 96.0 + float2(-time * 0.07, time * 0.05)) - 0.5) * (0.78 * wi + 0.25 * wp);
  ang += we * ((resonanceVnoise(c / 70.0 + float2(11.3, 4.2)) - 0.5) * 1.5
    + 0.55 * exp(-te * 1.9) * sin(7.0 * te - dp / 36.0));
  float2 td = resonanceCis(ang);

  e = resonanceSat(e);
  // Needles part around the mark, and around the viewfinder when there is one.
  float fin = u.touch.w;
  float keep = smoothstep(5.0, 22.0, resonanceSdBox(q, float2(max(fin - 30.0, 0.0))) - min(fin, 30.0));
  float moat = smoothstep(7.0, 22.0, D) * mix(1.0, keep, resonanceSat(fin / 100.0));
  float hl = s * (0.01 + 0.42 * pow(e, 0.78)) * mix(0.42, 1.0, coh);
  float rad = mix(0.43, 0.27 + 0.1 * e + 0.12 * front, smoothstep(0.0, 0.22, e));
  float al = (0.2 + 0.8 * pow(e, 0.6)) * M * moat;
  // Increase Contrast lifts the whole field without changing its tone.
  al = min(1.0, al * (1.0 + 0.35 * u.look.x));
  float warm = resonanceSat(we * (exp(-dp / 120.0) * 1.1 + 0.5 * swell));

  cells[idx].needle = float4(td, hl, rad);
  cells[idx].light = float4(al, e, warm, 0.0);
}

fragment float4 resonanceFragment(float4 position [[position]],
                                  constant ResonanceUniforms &u [[buffer(0)]],
                                  const device ResonanceCell *cells [[buffer(1)]]) {
  float k = u.res.z;
  float s = u.sb.z;
  float2 mc = u.mark.xy;
  float dark = u.mark.w;
  float wc = max(u.st.z, 0.0), we = max(u.st.w, 0.0);

  float2 p = position.xy / k;

  // Ground: pure black or paper, with a whisper of light pooled under the mark.
  float rm = length(p - mc);
  float pool = exp(-rm * rm / (165.0 * 165.0)) * u.sb.w;
  float3 col = resonancePaper(u);
  col += mix(float3(0.03, 0.03, 0.028), float3(0.040, 0.040, 0.046), dark) * pool * (1.0 + 0.5 * wc);
  col = mix(col, resonanceEmber(u), we * pool * mix(0.05, 0.035, dark));

  // One needle per lattice cell. The lattice is registered to the mark's own module.
  float2 cid = floor((p - mc) / s);
  int2 at = int2(cid + u.grid.zw);
  int2 hi = int2(u.grid.xy) - 1;
  bool live = at.x >= 0 && at.y >= 0 && at.x <= hi.x && at.y <= hi.y;
  int2 cellAt = clamp(at, int2(0), max(hi, int2(0)));
  ResonanceCell cell = cells[uint(cellAt.y) * uint(u.grid.x) + uint(cellAt.x)];
  float2 c = (cid + 0.5) * s + mc;
  float2 pp = p - c;
  float2 td = cell.needle.xy;
  float hl = cell.needle.z;
  float rad = cell.needle.w;
  float al = live ? cell.light.x : 0.0;
  float e = cell.light.y;
  float warm = cell.light.z;

  float along = clamp(dot(pp, td), -hl, hl);
  float dist = length(pp - td * along);
  float cov = resonanceSat(0.5 + (rad - dist) * k) * min(1.0, 2.0 * rad * k) * al;
  // A breath of light around each lit needle, on black only.
  float glow = exp(-dist * dist / 1.5) * al * e * 0.16 * dark;

  float3 tone = mix(resonanceInk(u), resonanceEmber(u), warm);
  col = mix(col, tone, resonanceSat(cov + glow));
  col = resonanceMarkOver(u, col, p, k);

  // Over the camera only the needles are drawn, premultiplied.
  float oa = resonanceSat(cov + glow);
  return mix(float4(col + resonanceDither(position.xy), 1.0), float4(float3(oa), oa), u.pb.z);
}
