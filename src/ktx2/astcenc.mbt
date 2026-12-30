// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Fast ASTC block and image encoder supporting 4x4, 5x5, 6x6, 8x8, 10x10, and
// 12x12 footprints: lossless void-extent encoding for constant blocks and
// CEM 12 (RGBA direct) dual-endpoint BISE-weighted encoding otherwise.

///|
/// Quantize an 8-bit color value `[0, 255]` into BISE level `q`.
fn quant_color(v : Int32, q : Int32) -> Int32 {
  let mx = ise_max(q)
  let qv = (v * mx + 127) / 255
  if qv < 0 {
    0
  } else if qv > mx {
    mx
  } else {
    qv
  }
}

///|
/// Quantize a normalized weight `[0, 64]` into BISE level `q`.
fn quant_weight(w : Int32, q : Int32) -> Int32 {
  let mx = ise_max(q)
  let qw = (w * mx + 32) / 64
  if qw < 0 {
    0
  } else if qw > mx {
    mx
  } else {
    qw
  }
}

///|
/// Build a 16-byte LDR void-extent ASTC block carrying a constant RGBA8 color.
fn encode_void_extent_ldr(r : Int32, g : Int32, b : Int32, a : Int32) -> Bytes {
  let raw : FixedArray[Byte] = FixedArray::make(16, b'\x00')
  // Block mode 0x1FC (LDR void-extent, bit 9 = 0), reserved bits [10..11] = 3
  write_bits_le(raw, 0, 11, 0x1FC)
  write_bits_le(raw, 11, 1, 1)
  // Void-extent coordinates: all 0xFFFF marks a constant-color block.
  write_bits_le(raw, 12, 13, 0x1FFF)
  write_bits_le(raw, 25, 13, 0x1FFF)
  write_bits_le(raw, 38, 13, 0x1FFF)
  write_bits_le(raw, 51, 13, 0x1FFF)
  // Replicate 8-bit channel to 16-bit UNORM.
  write_bits_le(raw, 64, 16, (r << 8) | r)
  write_bits_le(raw, 80, 16, (g << 8) | g)
  write_bits_le(raw, 96, 16, (b << 8) | b)
  write_bits_le(raw, 112, 16, (a << 8) | a)
  Bytes::from_array(raw)
}

///|
/// Encode a single `bw x bh` RGBA8 block (length `bw * bh * 4`) into a 16-byte
/// ASTC block. Uses lossless LDR void-extent for constant blocks and 1-partition
/// CEM 12 (RGBA direct) with a 4x4 weight grid otherwise.
pub fn encode_astc_block(rgba : BytesView, bw : Int32, bh : Int32) -> Bytes {
  let texels = bw * bh
  if rgba.length() < 4 || bw < 4 || bh < 4 || bw > 12 || bh > 12 {
    return encode_void_extent_ldr(0, 0, 0, 255)
  }
  let r_first = rgba[0].to_int()
  let g_first = rgba[1].to_int()
  let b_first = rgba[2].to_int()
  let a_first = rgba[3].to_int()
  let mut same = true
  let mut min_r = 255
  let mut min_g = 255
  let mut min_b = 255
  let mut min_a = 255
  let mut max_r = 0
  let mut max_g = 0
  let mut max_b = 0
  let mut max_a = 0
  for i in 0..<texels {
    let o = i * 4
    let r = if o < rgba.length() { rgba[o].to_int() } else { r_first }
    let g = if o + 1 < rgba.length() { rgba[o + 1].to_int() } else { g_first }
    let b = if o + 2 < rgba.length() { rgba[o + 2].to_int() } else { b_first }
    let a = if o + 3 < rgba.length() { rgba[o + 3].to_int() } else { a_first }
    if r != r_first || g != g_first || b != b_first || a != a_first {
      same = false
    }
    if r < min_r {
      min_r = r
    }
    if g < min_g {
      min_g = g
    }
    if b < min_b {
      min_b = b
    }
    if a < min_a {
      min_a = a
    }
    if r > max_r {
      max_r = r
    }
    if g > max_g {
      max_g = g
    }
    if b > max_b {
      max_b = b
    }
    if a > max_a {
      max_a = a
    }
  }
  if same {
    return encode_void_extent_ldr(r_first, g_first, b_first, a_first)
  }
  // Use a 4x4 weight grid (bm: w=4, h=4, dual_plane=false, r=4 => weight_quant=2 -> 2 bits/weight, 32 bits total).
  // bm layout: bits[1:0]=0, bits[3:2]=2 (r_hi=2), bit[4]=0 (r_low=0), bits[6:5]=2 (a=2 => h=4), bits[8:7]=0 (b=0 => w=4), bit[9]=0, bit[10]=0
  let bm = (2 << 2) | (2 << 5)
  let gw = 4
  let gh = 4
  let w_quant = 2 // 0..=3 (2 bits per weight)
  let w_bits = ise_bit_count(gw * gh, w_quant) // 32 bits
  let color_bits = 128 - w_bits - 17 // 79 bits for 8 RGBA direct values
  let mut color_q = 0
  for q in 0..<=20 {
    if ise_bit_count(8, q) <= color_bits {
      color_q = q
    }
  }
  // Quantize endpoints in CEM 12 layout: [r0, r1, g0, g1, b0, b1, a0, a1]
  // Note: max >= min so s1 >= s0 (no blue-contract swap triggered).
  let eps : FixedArray[Int32] = [
    quant_color(min_r, color_q),
    quant_color(max_r, color_q),
    quant_color(min_g, color_q),
    quant_color(max_g, color_q),
    quant_color(min_b, color_q),
    quant_color(max_b, color_q),
    quant_color(min_a, color_q),
    quant_color(max_a, color_q),
  ]
  let dr = max_r - min_r
  let dg = max_g - min_g
  let db = max_b - min_b
  let da = max_a - min_a
  let denom = dr * dr + dg * dg + db * db + da * da
  let q_weights : FixedArray[Int32] = FixedArray::make(gw * gh, 0)
  for gy in 0..<gh {
    let sy = (gy * (bh - 1) + (gh - 1) / 2) / (gh - 1)
    for gx in 0..<gw {
      let sx = (gx * (bw - 1) + (gw - 1) / 2) / (gw - 1)
      let o = (sy * bw + sx) * 4
      let r = if o < rgba.length() { rgba[o].to_int() } else { min_r }
      let g = if o + 1 < rgba.length() { rgba[o + 1].to_int() } else { min_g }
      let b = if o + 2 < rgba.length() { rgba[o + 2].to_int() } else { min_b }
      let a = if o + 3 < rgba.length() { rgba[o + 3].to_int() } else { min_a }
      let w64 = if denom > 0 {
        let dot = (r - min_r) * dr +
          (g - min_g) * dg +
          (b - min_b) * db +
          (a - min_a) * da
        (dot * 64 + denom / 2) / denom
      } else {
        0
      }
      q_weights[gy * gw + gx] = quant_weight(w64, w_quant)
    }
  }
  let raw : FixedArray[Byte] = FixedArray::make(16, b'\x00')
  write_bits_le(raw, 0, 11, bm)
  write_bits_le(raw, 11, 2, 0) // 1 partition
  write_bits_le(raw, 13, 4, 12) // CEM 12 (RGBA direct)
  pack_ise(raw, 17, eps, color_q)
  let rev : FixedArray[Byte] = FixedArray::make(16, b'\x00')
  pack_ise(rev, 0, q_weights, w_quant)
  let w_bytes = reverse_block_bytes(rev)
  for i in 12..<16 {
    raw[i] = w_bytes[i]
  }
  Bytes::from_array(raw)
}

///|
/// Encode an RGBA8 image (`width x height`) into tightly packed `bw x bh` ASTC
/// blocks (`((width + bw - 1) / bw) * ((height + bh - 1) / bh) * 16` bytes).
pub fn encode_astc_image(
  rgba : BytesView,
  width : Int32,
  height : Int32,
  bw : Int32,
  bh : Int32,
) -> Bytes {
  let bx_count = (width + bw - 1) / bw
  let by_count = (height + bh - 1) / bh
  let out : Array[Byte] = []
  let tile : FixedArray[Byte] = FixedArray::make(bw * bh * 4, b'\xFF')
  for by in 0..<by_count {
    for bx in 0..<bx_count {
      for ly in 0..<bh {
        let gy = by * bh + ly
        let cy = if gy < height { gy } else { height - 1 }
        for lx in 0..<bw {
          let gx = bx * bw + lx
          let cx = if gx < width { gx } else { width - 1 }
          let src = (cy * width + cx) * 4
          let dst = (ly * bw + lx) * 4
          if src + 3 < rgba.length() {
            tile[dst] = rgba[src]
            tile[dst + 1] = rgba[src + 1]
            tile[dst + 2] = rgba[src + 2]
            tile[dst + 3] = rgba[src + 3]
          }
        }
      }
      let blk = encode_astc_block(Bytes::from_array(tile), bw, bh)
      for i in 0..<16 {
        out.push(blk[i])
      }
    }
  }
  Bytes::from_array(out)
}
