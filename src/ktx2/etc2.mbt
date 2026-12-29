// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Software ETC1/ETC2 individual/differential 4x4 block decoder and encoder,
// plus EAC R11 single-channel normal-map block decoder.

///|
let etc_modifiers : FixedArray[FixedArray[Int32]] = [
  [2, 8, -2, -8],
  [5, 17, -5, -17],
  [9, 29, -9, -29],
  [13, 42, -13, -42],
  [18, 60, -18, -60],
  [24, 80, -24, -80],
  [33, 106, -33, -106],
  [47, 183, -47, -183],
]

///|
fn clamp8(v : Int32) -> Int32 {
  if v < 0 {
    0
  } else if v > 255 {
    255
  } else {
    v
  }
}

///|
fn expand4(v : Int32) -> Int32 {
  (v << 4) | v
}

///|
fn expand5(v : Int32) -> Int32 {
  (v << 3) | (v >> 2)
}

///|
fn sign3(v : Int32) -> Int32 {
  if (v & 4) != 0 {
    v - 8
  } else {
    v
  }
}

///|
/// Decode an 8-byte ETC1/ETC2 (individual or differential mode) 4x4 RGB block
/// into 64 RGBA8 bytes (row-major, alpha = 255).
pub fn decode_etc2_block(block : BytesView) -> FixedArray[Byte] {
  let out : FixedArray[Byte] = FixedArray::make(64, b'\xFF')
  if block.length() < 8 {
    return out
  }
  let b0 = block[0].to_int()
  let b1 = block[1].to_int()
  let b2 = block[2].to_int()
  let b3 = block[3].to_int()
  let b4 = block[4].to_int()
  let b5 = block[5].to_int()
  let b6 = block[6].to_int()
  let b7 = block[7].to_int()
  let diff = (b3 & 2) != 0
  let flip = (b3 & 1) != 0
  let cw0 = (b3 >> 5) & 7
  let cw1 = (b3 >> 2) & 7
  let (r0, g0, bl0, r1, g1, bl1) = if diff {
    let br0 = (b0 >> 3) & 31
    let bg0 = (b1 >> 3) & 31
    let bb0 = (b2 >> 3) & 31
    let br1 = br0 + sign3(b0 & 7)
    let bg1 = bg0 + sign3(b1 & 7)
    let bb1 = bb0 + sign3(b2 & 7)
    (
      expand5(br0),
      expand5(bg0),
      expand5(bb0),
      expand5(if br1 < 0 { 0 } else if br1 > 31 { 31 } else { br1 }),
      expand5(if bg1 < 0 { 0 } else if bg1 > 31 { 31 } else { bg1 }),
      expand5(if bb1 < 0 { 0 } else if bb1 > 31 { 31 } else { bb1 }),
    )
  } else {
    (
      expand4((b0 >> 4) & 15),
      expand4((b1 >> 4) & 15),
      expand4((b2 >> 4) & 15),
      expand4(b0 & 15),
      expand4(b1 & 15),
      expand4(b2 & 15),
    )
  }
  let msb = (b4 << 8) | b5
  let lsb = (b6 << 8) | b7
  for y in 0..<4 {
    for x in 0..<4 {
      let bit_idx = x * 4 + y
      let idx = (((msb >> bit_idx) & 1) << 1) | ((lsb >> bit_idx) & 1)
      let use_second = if flip { y >= 2 } else { x >= 2 }
      let cw = if use_second { cw1 } else { cw0 }
      let mod_idx = match idx {
        0 => 2
        1 => 3
        2 => 0
        _ => 1
      }
      let d = etc_modifiers[cw][mod_idx]
      let br = if use_second { r1 } else { r0 }
      let bg = if use_second { g1 } else { g0 }
      let bb = if use_second { bl1 } else { bl0 }
      let off = (y * 4 + x) * 4
      out[off] = clamp8(br + d).to_byte()
      out[off + 1] = clamp8(bg + d).to_byte()
      out[off + 2] = clamp8(bb + d).to_byte()
      out[off + 3] = b'\xFF'
    }
  }
  out
}

///|
/// Encode a 4x4 RGBA8 block (64 bytes) into an 8-byte ETC1/ETC2 differential block
/// using two subblock base averages.
pub fn encode_etc2_block(rgba : BytesView) -> Bytes {
  let mut r0 = 0
  let mut g0 = 0
  let mut b0 = 0
  let mut r1 = 0
  let mut g1 = 0
  let mut b1 = 0
  for y in 0..<4 {
    for x in 0..<4 {
      let off = (y * 4 + x) * 4
      if off + 2 < rgba.length() {
        let r = rgba[off].to_int()
        let g = rgba[off + 1].to_int()
        let b = rgba[off + 2].to_int()
        if x < 2 {
          r0 = r0 + r
          g0 = g0 + g
          b0 = b0 + b
        } else {
          r1 = r1 + r
          g1 = g1 + g
          b1 = b1 + b
        }
      }
    }
  }
  let q0r = ((r0 / 8) >> 4) & 15
  let q0g = ((g0 / 8) >> 4) & 15
  let q0b = ((b0 / 8) >> 4) & 15
  let q1r = ((r1 / 8) >> 4) & 15
  let q1g = ((g1 / 8) >> 4) & 15
  let q1b = ((b1 / 8) >> 4) & 15
  Bytes::from_array([
    ((q0r << 4) | q1r).to_byte(),
    ((q0g << 4) | q1g).to_byte(),
    ((q0b << 4) | q1b).to_byte(),
    b'\x00',
    b'\x00',
    b'\x00',
    b'\x00',
    b'\x00',
  ])
}

///|
/// Decode an 8-byte EAC R11 unsigned block into 16 16-bit samples (`[0, 65535]`).
pub fn decode_eac_r11_block(block : BytesView) -> FixedArray[Int32] {
  let out : FixedArray[Int32] = FixedArray::make(16, 0)
  if block.length() < 8 {
    return out
  }
  let base = block[0].to_int()
  let mult = (block[1].to_int() >> 4) & 15
  let _ = block[1].to_int() & 15
  let base_val = base * 8 + 4
  let step = if mult == 0 { 1 } else { mult * 8 }
  let bits_hi = (block[2].to_int().to_int64() << 40) |
    (block[3].to_int().to_int64() << 32) |
    (block[4].to_int().to_int64() << 24) |
    (block[5].to_int().to_int64() << 16) |
    (block[6].to_int().to_int64() << 8) |
    block[7].to_int().to_int64()
  for i in 0..<16 {
    let shift = 45 - i * 3
    let code = ((bits_hi >> shift) & 7L).to_int()
    let delta = (code - 3) * step
    let v = (base_val + delta) * 32
    out[i] = if v < 0 { 0 } else if v > 65535 { 65535 } else { v }
  }
  out
}
