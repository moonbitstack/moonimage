// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// ASTC Color Endpoint Mode (CEM) unpacking, weight grid bilinear sampling,
// and IEEE-754 binary16 conversion helpers (Khronos DFS §C.2).

///|
/// Convert an IEEE-754 binary16 bit pattern to `Double`.
fn f16_to_double(h : Int32) -> Double {
  let sign = if (h & 0x8000) != 0 { -1.0 } else { 1.0 }
  let exp = (h >> 10) & 0x1F
  let frac = h & 0x3FF
  if exp == 0 {
    if frac == 0 {
      0.0
    } else {
      sign * frac.to_double() * (1.0 / 16777216.0)
    }
  } else if exp == 31 {
    if frac == 0 {
      sign * 65504.0
    } else {
      0.0
    }
  } else {
    let mant = 1.0 + frac.to_double() / 1024.0
    let shift = exp - 15
    if shift >= 0 {
      sign * mant * (1L << shift).to_double()
    } else {
      sign * mant / (1L << -shift).to_double()
    }
  }
}

///|
fn clamp_double_u8(v : Double) -> Byte {
  let s = (v * 255.0 + 0.5).to_int()
  if s < 0 {
    b'\x00'
  } else if s > 255 {
    b'\xFF'
  } else {
    s.to_byte()
  }
}

///|
/// Unpack an RGBA endpoint pair `(e0, e1)` for a given Color Endpoint Mode.
fn decode_endpoints(
  cem : Int32,
  v : FixedArray[Int32],
  off : Int32,
) -> ((Int32, Int32, Int32, Int32), (Int32, Int32, Int32, Int32)) {
  fn cl(x : Int32) -> Int32 {
    if x < 0 {
      0
    } else if x > 255 {
      255
    } else {
      x
    }
  }
  fn bts(b : Int32, d : Int32) -> (Int32, Int32) {
    let sd = if d >= 128 { d - 256 } else { d }
    (cl(b), cl(b + sd))
  }
  fn blue_contract(
    r : Int32,
    g : Int32,
    b : Int32,
    a : Int32,
  ) -> (Int32, Int32, Int32, Int32) {
    ((r + b) >> 1, (g + b) >> 1, b, a)
  }
  match cem {
    0 => {
      let v0 = v[off]
      let v1 = v[off + 1]
      ((v0, v0, v0, 255), (v1, v1, v1, 255))
    }
    1 => {
      let (l0, l1) = bts(v[off], v[off + 1])
      ((l0, l0, l0, 255), (l1, l1, l1, 255))
    }
    4 => {
      let l0 = v[off]
      let l1 = v[off + 1]
      let a0 = v[off + 2]
      let a1 = v[off + 3]
      ((l0, l0, l0, a0), (l1, l1, l1, a1))
    }
    5 => {
      let (l0, l1) = bts(v[off], v[off + 1])
      let (a0, a1) = bts(v[off + 2], v[off + 3])
      ((l0, l0, l0, a0), (l1, l1, l1, a1))
    }
    6 => {
      let r1 = v[off]
      let g1 = v[off + 1]
      let b1 = v[off + 2]
      let s = v[off + 3]
      (((r1 * s) >> 8, (g1 * s) >> 8, (b1 * s) >> 8, 255), (r1, g1, b1, 255))
    }
    8 => {
      let s0 = v[off] + v[off + 2] + v[off + 4]
      let s1 = v[off + 1] + v[off + 3] + v[off + 5]
      if s1 >= s0 {
        (
          (v[off], v[off + 2], v[off + 4], 255),
          (v[off + 1], v[off + 3], v[off + 5], 255),
        )
      } else {
        (
          blue_contract(v[off + 1], v[off + 3], v[off + 5], 255),
          blue_contract(v[off], v[off + 2], v[off + 4], 255),
        )
      }
    }
    9 => {
      let (r0, r1) = bts(v[off], v[off + 1])
      let (g0, g1) = bts(v[off + 2], v[off + 3])
      let (b0, b1) = bts(v[off + 4], v[off + 5])
      ((r0, g0, b0, 255), (r1, g1, b1, 255))
    }
    10 => {
      let r1 = v[off]
      let g1 = v[off + 1]
      let b1 = v[off + 2]
      let s = v[off + 3]
      let a0 = v[off + 4]
      let a1 = v[off + 5]
      (((r1 * s) >> 8, (g1 * s) >> 8, (b1 * s) >> 8, a0), (r1, g1, b1, a1))
    }
    12 => {
      let s0 = v[off] + v[off + 2] + v[off + 4]
      let s1 = v[off + 1] + v[off + 3] + v[off + 5]
      if s1 >= s0 {
        (
          (v[off], v[off + 2], v[off + 4], v[off + 6]),
          (v[off + 1], v[off + 3], v[off + 5], v[off + 7]),
        )
      } else {
        (
          blue_contract(v[off + 1], v[off + 3], v[off + 5], v[off + 7]),
          blue_contract(v[off], v[off + 2], v[off + 4], v[off + 6]),
        )
      }
    }
    13 => {
      let (r0, r1) = bts(v[off], v[off + 1])
      let (g0, g1) = bts(v[off + 2], v[off + 3])
      let (b0, b1) = bts(v[off + 4], v[off + 5])
      let (a0, a1) = bts(v[off + 6], v[off + 7])
      ((r0, g0, b0, a0), (r1, g1, b1, a1))
    }
    _ => ((255, 0, 255, 255), (255, 0, 255, 255))
  }
}

///|
fn cem_value_count(cem : Int32) -> Int32 {
  ((cem >> 2) + 1) * 2
}

///|
/// Bilinearly sample a `gw x gh` weight grid (values in `[0, 64]`) at texel `(x, y)`
/// inside a `bw x bh` block.
fn sample_weight(
  grid : FixedArray[Int32],
  gw : Int32,
  gh : Int32,
  stride : Int32,
  plane : Int32,
  x : Int32,
  y : Int32,
  bw : Int32,
  bh : Int32,
) -> Int32 {
  let ds = if bw > 1 { (1024 + (bw - 1) / 2) / (bw - 1) } else { 0 }
  let dt = if bh > 1 { (1024 + (bh - 1) / 2) / (bh - 1) } else { 0 }
  let cs = ds * x
  let ct = dt * y
  let gs = (cs * (gw - 1) + 32) >> 6
  let gt = (ct * (gh - 1) + 32) >> 6
  let js = gs >> 4
  let jt = gt >> 4
  let fs = gs & 15
  let ft = gt & 15
  let v0 = jt * gw + js
  let mut p00 = 0
  let mut p01 = 0
  let mut p10 = 0
  let mut p11 = 0
  if v0 * stride + plane < grid.length() {
    p00 = grid[v0 * stride + plane]
  }
  if js + 1 < gw && (v0 + 1) * stride + plane < grid.length() {
    p01 = grid[(v0 + 1) * stride + plane]
  }
  if jt + 1 < gh && (v0 + gw) * stride + plane < grid.length() {
    p10 = grid[(v0 + gw) * stride + plane]
  }
  if js + 1 < gw &&
    jt + 1 < gh &&
    (v0 + gw + 1) * stride + plane < grid.length() {
    p11 = grid[(v0 + gw + 1) * stride + plane]
  }
  let w11 = (fs * ft + 8) >> 4
  let w10 = ft - w11
  let w01 = fs - w11
  let w00 = 16 - fs - ft + w11
  (p00 * w00 + p01 * w01 + p10 * w10 + p11 * w11 + 8) >> 4
}
