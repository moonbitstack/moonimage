// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Software ASTC block decoder supporting 4x4, 5x5, 6x6, 8x8, 10x10, and 12x12
// footprints (LDR and HDR void-extent, BISE weights, dual-plane, and
// multi-partition blocks per Khronos DFS §C.2).

///|
/// Reverse the bit order of a 16-byte ASTC block so weights can be read from
/// bit 0 upwards.
fn reverse_block_bytes(src : FixedArray[Byte]) -> FixedArray[Byte] {
  let rev : FixedArray[Byte] = FixedArray::make(16, b'\x00')
  for i in 0..<16 {
    let b = src[15 - i].to_int()
    let mut r = 0
    for j in 0..<8 {
      r = (r << 1) | ((b >> j) & 1)
    }
    rev[i] = r.to_byte()
  }
  rev
}

///|
priv struct BlockMode {
  w : Int32
  h : Int32
  dual_plane : Bool
  weight_quant : Int32
}

///|
fn parse_block_mode(bm : Int32) -> BlockMode? {
  let r_low = (bm >> 4) & 1
  let h_bit = (bm >> 9) & 1
  let dp = (bm & 0x400) != 0
  let mut w = 0
  let mut h = 0
  let mut r_hi = 0
  if (bm & 3) == 0 {
    if (bm & 0x1C0) == 0x1C0 {
      return None
    }
    let a = (bm >> 5) & 3
    let b = (bm >> 7) & 3
    r_hi = (bm >> 2) & 3
    match (bm >> 7) & 3 {
      0 => {
        w = b + 4
        h = a + 2
      }
      1 => {
        w = b + 8
        h = a + 2
      }
      2 => {
        w = a + 2
        h = b + 8
      }
      _ =>
        if (bm & 0x40) != 0 {
          w = a + 2
          h = ((bm >> 5) & 1) + 6
        } else {
          w = ((bm >> 5) & 1) + 6
          h = a + 2
        }
    }
  } else {
    let a = (bm >> 5) & 3
    let b = (bm >> 7) & 3
    r_hi = ((bm >> 2) & 3) | ((bm & 3) << 2)
    match bm & 3 {
      0 => {
        w = b + 4
        h = a + 2
      }
      1 => {
        w = b + 8
        h = a + 2
      }
      2 => {
        w = a + 2
        h = b + 8
      }
      _ =>
        if (b & 2) != 0 {
          w = (b & 1) + 2
          h = a + 2
        } else {
          w = a + 2
          h = (b & 1) + 2
        }
    }
  }
  let r = (r_hi << 1) | r_low
  let q = if h_bit == 0 {
    match r {
      2 => 0
      3 => 1
      4 => 2
      5 => 3
      6 => 4
      7 => 5
      _ => return None
    }
  } else {
    match r {
      2 => 6
      3 => 7
      4 => 8
      5 => 9
      6 => 10
      7 => 11
      _ => return None
    }
  }
  Some({ w, h, dual_plane: dp, weight_quant: q, })
}

///|
fn fill_constant(
  out : FixedArray[Byte],
  count : Int32,
  r : Byte,
  g : Byte,
  b : Byte,
  a : Byte,
) -> Unit {
  for i in 0..<count {
    let o = i * 4
    out[o] = r
    out[o + 1] = g
    out[o + 2] = b
    out[o + 3] = a
  }
}

///|
/// Decode a single 16-byte ASTC block of footprint `bw x bh` into `bw * bh * 4`
/// RGBA8 bytes (row-major). Supports LDR & HDR void-extent blocks as well as
/// general weighted multi-partition blocks.
pub fn decode_astc_block(
  block : BytesView,
  bw : Int32,
  bh : Int32,
) -> FixedArray[Byte] {
  let texels = bw * bh
  let out : FixedArray[Byte] = FixedArray::make(texels * 4, b'\xFF')
  if block.length() < 16 || bw < 4 || bh < 4 || bw > 12 || bh > 12 {
    fill_constant(out, texels, b'\xFF', b'\x00', b'\xFF', b'\xFF')
    return out
  }
  let raw : FixedArray[Byte] = FixedArray::make(16, b'\x00')
  for i in 0..<16 {
    raw[i] = block[i]
  }
  let bm = read_bits_le(raw, 0, 11)
  if (bm & 0x1FF) == 0x1FC {
    let is_hdr = (bm & 0x200) != 0
    let r16 = read_bits_le(raw, 64, 16)
    let g16 = read_bits_le(raw, 80, 16)
    let b16 = read_bits_le(raw, 96, 16)
    let a16 = read_bits_le(raw, 112, 16)
    if is_hdr {
      fill_constant(
        out,
        texels,
        clamp_double_u8(f16_to_double(r16)),
        clamp_double_u8(f16_to_double(g16)),
        clamp_double_u8(f16_to_double(b16)),
        clamp_double_u8(f16_to_double(a16)),
      )
    } else {
      fill_constant(
        out,
        texels,
        (r16 >> 8).to_byte(),
        (g16 >> 8).to_byte(),
        (b16 >> 8).to_byte(),
        (a16 >> 8).to_byte(),
      )
    }
    return out
  }
  let mode = match parse_block_mode(bm) {
    Some(m) => m
    None => {
      fill_constant(out, texels, b'\xFF', b'\x00', b'\xFF', b'\xFF')
      return out
    }
  }
  let part_count = read_bits_le(raw, 11, 2) + 1
  let mut bit_pos = 13
  let mut seed = 0
  let cems : FixedArray[Int32] = FixedArray::make(4, 0)
  if part_count == 1 {
    cems[0] = read_bits_le(raw, 13, 4)
    bit_pos = 17
  } else {
    seed = read_bits_le(raw, 13, 10)
    let cem_base = read_bits_le(raw, 23, 6)
    bit_pos = 29
    let base_class = cem_base & 3
    if base_class == 0 {
      for p in 0..<part_count {
        cems[p] = cem_base >> 2
      }
    } else {
      for p in 0..<part_count {
        cems[p] = (base_class - 1) << 2
      }
    }
  }
  let stride = if mode.dual_plane { 2 } else { 1 }
  let w_count = mode.w * mode.h * stride
  let w_bits = ise_bit_count(w_count, mode.weight_quant)
  let rev = reverse_block_bytes(raw)
  let raw_weights = unpack_ise(rev, 0, w_count, mode.weight_quant)
  let weights : FixedArray[Int32] = FixedArray::make(w_count, 0)
  for i in 0..<w_count {
    weights[i] = unquant_weight(raw_weights[i], mode.weight_quant)
  }
  let mut plane2_ch = -1
  let mut color_bits = 128 - w_bits - bit_pos
  if mode.dual_plane && part_count < 4 {
    plane2_ch = read_bits_le(raw, 128 - w_bits - 2, 2)
    color_bits = color_bits - 2
  }
  let mut total_vals = 0
  for p in 0..<part_count {
    total_vals = total_vals + cem_value_count(cems[p])
  }
  let mut color_q = 0
  for q in 0..<=20 {
    if ise_bit_count(total_vals, q) <= color_bits {
      color_q = q
    }
  }
  let raw_colors = unpack_ise(raw, bit_pos, total_vals, color_q)
  let colors : FixedArray[Int32] = FixedArray::make(total_vals, 0)
  for i in 0..<total_vals {
    colors[i] = unquant_color(raw_colors[i], color_q)
  }
  let ep0 : Array[(Int32, Int32, Int32, Int32)] = []
  let ep1 : Array[(Int32, Int32, Int32, Int32)] = []
  let mut coff = 0
  for p in 0..<part_count {
    let pair = decode_endpoints(cems[p], colors, coff)
    ep0.push(pair.0)
    ep1.push(pair.1)
    coff = coff + cem_value_count(cems[p])
  }
  for y in 0..<bh {
    for x in 0..<bw {
      let part = select_partition(seed, x, y, bw, bh, part_count)
      let p0 = ep0[part]
      let p1 = ep1[part]
      let w0 = sample_weight(weights, mode.w, mode.h, stride, 0, x, y, bw, bh)
      let w1 = if mode.dual_plane {
        sample_weight(weights, mode.w, mode.h, stride, 1, x, y, bw, bh)
      } else {
        w0
      }
      let wr = if plane2_ch == 0 { w1 } else { w0 }
      let wg = if plane2_ch == 1 { w1 } else { w0 }
      let wb = if plane2_ch == 2 { w1 } else { w0 }
      let wa = if plane2_ch == 3 { w1 } else { w0 }
      let r = (p0.0 * (64 - wr) + p1.0 * wr + 32) >> 6
      let g = (p0.1 * (64 - wg) + p1.1 * wg + 32) >> 6
      let b = (p0.2 * (64 - wb) + p1.2 * wb + 32) >> 6
      let a = (p0.3 * (64 - wa) + p1.3 * wa + 32) >> 6
      let o = (y * bw + x) * 4
      out[o] = (if r < 0 { 0 } else if r > 255 { 255 } else { r }).to_byte()
      out[o + 1] = (if g < 0 { 0 } else if g > 255 { 255 } else { g }).to_byte()
      out[o + 2] = (if b < 0 { 0 } else if b > 255 { 255 } else { b }).to_byte()
      out[o + 3] = (if a < 0 { 0 } else if a > 255 { 255 } else { a }).to_byte()
    }
  }
  out
}

///|
/// Decode an ASTC-compressed image of dimensions `width x height` using `bw x bh`
/// blocks into a flat `width * height * 4` RGBA8 array.
pub fn decode_astc_image(
  blocks : BytesView,
  width : Int32,
  height : Int32,
  bw : Int32,
  bh : Int32,
) -> FixedArray[Byte] {
  let out : FixedArray[Byte] = FixedArray::make(width * height * 4, b'\xFF')
  let bx_count = (width + bw - 1) / bw
  let by_count = (height + bh - 1) / bh
  for by in 0..<by_count {
    for bx in 0..<bx_count {
      let idx = (by * bx_count + bx) * 16
      if idx + 16 > blocks.length() {
        break
      }
      let decoded = decode_astc_block(blocks[idx:idx + 16], bw, bh)
      for ly in 0..<bh {
        let gy = by * bh + ly
        if gy >= height {
          continue
        }
        for lx in 0..<bw {
          let gx = bx * bw + lx
          if gx >= width {
            continue
          }
          let src = (ly * bw + lx) * 4
          let dst = (gy * width + gx) * 4
          out[dst] = decoded[src]
          out[dst + 1] = decoded[src + 1]
          out[dst + 2] = decoded[src + 2]
          out[dst + 3] = decoded[src + 3]
        }
      }
    }
  }
  out
}
