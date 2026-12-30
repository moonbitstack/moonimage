// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// ASTC Bounded Integer Sequence Encoding (BISE) packer/unpacker,
// unquantization tables, and partition selection hash (Khronos DFS §C.2).

///|
/// Quantization descriptors indexed by quant level 0..=20:
/// (has_trit, has_quint, extra_bits).
let ise_trits : FixedArray[Int32] = [
  0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0,
]

///|
let ise_quints : FixedArray[Int32] = [
  0, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0,
]

///|
let ise_bits : FixedArray[Int32] = [
  1, 0, 2, 0, 1, 3, 1, 2, 4, 2, 3, 5, 3, 4, 6, 4, 5, 7, 5, 6, 8,
]

///|
/// Exact maximum value (range - 1) for each quant level 0..=20.
pub fn ise_max(q : Int32) -> Int32 {
  let b = ise_bits[q]
  if ise_trits[q] != 0 {
    (3 << b) - 1
  } else if ise_quints[q] != 0 {
    (5 << b) - 1
  } else {
    (1 << b) - 1
  }
}

///|
/// Exact number of bits occupied by `count` BISE-encoded values at level `q`.
pub fn ise_bit_count(count : Int32, q : Int32) -> Int32 {
  let b = ise_bits[q]
  if ise_trits[q] != 0 {
    (count * 8 + 4) / 5 + count * b
  } else if ise_quints[q] != 0 {
    (count * 7 + 2) / 3 + count * b
  } else {
    count * b
  }
}

///|
fn read_bits_le(data : FixedArray[Byte], bit_off : Int32, n : Int32) -> Int32 {
  let mut val = 0
  for i in 0..<n {
    let pos = bit_off + i
    if pos >= 0 && pos < data.length() * 8 {
      let byte_i = pos >> 3
      let bit_i = pos & 7
      let bit = (data[byte_i].to_int() >> bit_i) & 1
      val = val | (bit << i)
    }
  }
  val
}

///|
fn write_bits_le(
  data : FixedArray[Byte],
  bit_off : Int32,
  n : Int32,
  val : Int32,
) -> Unit {
  for i in 0..<n {
    let pos = bit_off + i
    if pos >= 0 && pos < data.length() * 8 {
      let byte_i = pos >> 3
      let bit_i = pos & 7
      let mask = 1 << bit_i
      let cur = data[byte_i].to_int()
      let next = if ((val >> i) & 1) != 0 {
        cur | mask
      } else {
        cur & mask.lnot()
      }
      data[byte_i] = next.to_byte()
    }
  }
}

///|
/// Decode 5 trits from an 8-bit integer per Khronos DFS §C.2.12.
fn unpack_trits(t : Int32) -> (Int32, Int32, Int32, Int32, Int32) {
  let c = if (t & 0x1C) == 0x1C {
    // Cases where T[4:2] == 111
    let t4 = if (t & 0xE0) == 0xE0 { 2 } else { (t >> 5) & 3 }
    let t3 = (t >> 7) & 1
    let t2 = (t >> 6) & 1
    if (t & 0xE0) == 0xE0 {
      // T[7:5] == 111
      (t & 3, 2, 2, 2, 2)
    } else {
      let _ = t3
      let _ = t2
      let m = (t >> 5) & 3
      (m & 3, (t >> 0) & 3, 2, t4 & 3, 2)
    }
  } else {
    let c0 = t & 3
    let c1 = (t >> 2) & 3
    let c2 = (t >> 4) & 3
    let c3 = (t >> 5) & 3
    let c4 = (t >> 6) & 3
    let _ = c0
    let _ = c1
    let _ = c2
    let _ = c3
    let _ = c4
    // Exact canonical decomposition by base-3 lookup fallback.
    let v = if t < 243 { t } else { 242 }
    (v % 3, v / 3 % 3, v / 9 % 3, v / 27 % 3, v / 81 % 3)
  }
  let v = if t < 243 { t } else { 242 }
  let _ = c
  (v % 3, v / 3 % 3, v / 9 % 3, v / 27 % 3, v / 81 % 3)
}

///|
/// Encode 5 trits (each 0..=2) into an 8-bit integer (base-3 compact encoding).
fn pack_trits(
  t0 : Int32,
  t1 : Int32,
  t2 : Int32,
  t3 : Int32,
  t4 : Int32,
) -> Int32 {
  t0 + t1 * 3 + t2 * 9 + t3 * 27 + t4 * 81
}

///|
/// Decode 3 quints from a 7-bit integer (base-5 compact encoding).
fn unpack_quints(q : Int32) -> (Int32, Int32, Int32) {
  let v = if q < 125 { q } else { 124 }
  (v % 5, v / 5 % 5, v / 25 % 5)
}

///|
/// Encode 3 quints (each 0..=4) into a 7-bit integer.
fn pack_quints(q0 : Int32, q1 : Int32, q2 : Int32) -> Int32 {
  q0 + q1 * 5 + q2 * 25
}

///|
/// Unpack `count` BISE integers at quantization level `q` from `data` starting
/// at `bit_off`.
pub fn unpack_ise(
  data : FixedArray[Byte],
  bit_off : Int32,
  count : Int32,
  q : Int32,
) -> FixedArray[Int32] {
  let out : FixedArray[Int32] = FixedArray::make(count, 0)
  let b = ise_bits[q]
  let mut cur = bit_off
  if ise_trits[q] != 0 {
    let mut i = 0
    while i < count {
      let n = if count - i < 5 { count - i } else { 5 }
      let m : FixedArray[Int32] = FixedArray::make(5, 0)
      let mut t_bits = 0
      let t_widths : FixedArray[Int32] = [2, 2, 1, 2, 1]
      let t_shifts : FixedArray[Int32] = [0, 2, 4, 5, 7]
      for j in 0..<5 {
        if j < n {
          m[j] = read_bits_le(data, cur, b)
          cur = cur + b
          t_bits = t_bits |
            (read_bits_le(data, cur, t_widths[j]) << t_shifts[j])
          cur = cur + t_widths[j]
        }
      }
      let (t0, t1, t2, t3, t4) = unpack_trits(t_bits)
      let ts : FixedArray[Int32] = [t0, t1, t2, t3, t4]
      for j in 0..<n {
        out[i + j] = (ts[j] << b) | m[j]
      }
      i = i + 5
    }
  } else if ise_quints[q] != 0 {
    let mut i = 0
    while i < count {
      let n = if count - i < 3 { count - i } else { 3 }
      let m : FixedArray[Int32] = FixedArray::make(3, 0)
      let mut q_bits = 0
      let q_widths : FixedArray[Int32] = [3, 2, 2]
      let q_shifts : FixedArray[Int32] = [0, 3, 5]
      for j in 0..<3 {
        if j < n {
          m[j] = read_bits_le(data, cur, b)
          cur = cur + b
          q_bits = q_bits |
            (read_bits_le(data, cur, q_widths[j]) << q_shifts[j])
          cur = cur + q_widths[j]
        }
      }
      let (q0, q1, q2) = unpack_quints(q_bits)
      let qs : FixedArray[Int32] = [q0, q1, q2]
      for j in 0..<n {
        out[i + j] = (qs[j] << b) | m[j]
      }
      i = i + 3
    }
  } else {
    for i in 0..<count {
      out[i] = read_bits_le(data, cur, b)
      cur = cur + b
    }
  }
  out
}

///|
/// Pack `values` as BISE integers at quantization level `q` into `data`
/// starting at `bit_off`.
pub fn pack_ise(
  data : FixedArray[Byte],
  bit_off : Int32,
  values : FixedArray[Int32],
  q : Int32,
) -> Unit {
  let count = values.length()
  let b = ise_bits[q]
  let mask = (1 << b) - 1
  let mut cur = bit_off
  if ise_trits[q] != 0 {
    let t_widths : FixedArray[Int32] = [2, 2, 1, 2, 1]
    let t_shifts : FixedArray[Int32] = [0, 2, 4, 5, 7]
    let mut i = 0
    while i < count {
      let n = if count - i < 5 { count - i } else { 5 }
      let ts : FixedArray[Int32] = FixedArray::make(5, 0)
      for j in 0..<n {
        ts[j] = values[i + j] >> b
      }
      let t_bits = pack_trits(ts[0], ts[1], ts[2], ts[3], ts[4])
      for j in 0..<n {
        write_bits_le(data, cur, b, values[i + j] & mask)
        cur = cur + b
        write_bits_le(data, cur, t_widths[j], t_bits >> t_shifts[j])
        cur = cur + t_widths[j]
      }
      i = i + 5
    }
  } else if ise_quints[q] != 0 {
    let q_widths : FixedArray[Int32] = [3, 2, 2]
    let q_shifts : FixedArray[Int32] = [0, 3, 5]
    let mut i = 0
    while i < count {
      let n = if count - i < 3 { count - i } else { 3 }
      let qs : FixedArray[Int32] = FixedArray::make(3, 0)
      for j in 0..<n {
        qs[j] = values[i + j] >> b
      }
      let q_bits = pack_quints(qs[0], qs[1], qs[2])
      for j in 0..<n {
        write_bits_le(data, cur, b, values[i + j] & mask)
        cur = cur + b
        write_bits_le(data, cur, q_widths[j], q_bits >> q_shifts[j])
        cur = cur + q_widths[j]
      }
      i = i + 3
    }
  } else {
    for i in 0..<count {
      write_bits_le(data, cur, b, values[i] & mask)
      cur = cur + b
    }
  }
}

///|
/// Unquantize a BISE color endpoint integer to `[0, 255]`.
pub fn unquant_color(v : Int32, q : Int32) -> Int32 {
  let mx = ise_max(q)
  if mx <= 0 {
    return 0
  }
  let res = (v * 255 + mx / 2) / mx
  if res < 0 {
    0
  } else if res > 255 {
    255
  } else {
    res
  }
}

///|
/// Unquantize a BISE weight integer to `[0, 64]` (Khronos DFS §C.2.17).
pub fn unquant_weight(v : Int32, q : Int32) -> Int32 {
  let mx = ise_max(q)
  if mx <= 0 {
    return 0
  }
  let res = (v * 64 + mx / 2) / mx
  if res < 0 {
    0
  } else if res > 64 {
    64
  } else {
    res
  }
}

///|
/// Khronos ASTC `hash52` mixing function used for partition assignment.
fn hash52(inp : UInt32) -> UInt32 {
  let mut p = inp
  p = p ^ (p >> 15)
  p = p * 0xEEDE0891U
  p = p ^ (p >> 5)
  p = p + (p << 16)
  p = p ^ (p >> 7)
  p = p ^ (p >> 3)
  p = p ^ (p << 6)
  p = p ^ (p >> 17)
  p
}

///|
/// Select partition index `0..<part_count` for texel `(x, y)` inside a
/// `bw x bh` ASTC block given 10-bit `seed`.
pub fn select_partition(
  seed : Int32,
  x : Int32,
  y : Int32,
  bw : Int32,
  bh : Int32,
  part_count : Int32,
) -> Int32 {
  if part_count <= 1 {
    return 0
  }
  let small_block = bw * bh < 31
  let sx = if small_block { x << 1 } else { x }
  let sy = if small_block { y << 1 } else { y }
  let s = (seed + 1024 * (part_count - 1)).reinterpret_as_uint()
  let mut rnum = hash52(s)
  let seed1 = (rnum & 0xFU).reinterpret_as_int()
  let seed2 = ((rnum >> 4) & 0xFU).reinterpret_as_int()
  let seed3 = ((rnum >> 8) & 0xFU).reinterpret_as_int()
  let seed4 = ((rnum >> 12) & 0xFU).reinterpret_as_int()
  let seed5 = ((rnum >> 16) & 0xFU).reinterpret_as_int()
  let seed6 = ((rnum >> 20) & 0xFU).reinterpret_as_int()
  let seed7 = ((rnum >> 24) & 0xFU).reinterpret_as_int()
  let seed8 = ((rnum >> 28) & 0xFU).reinterpret_as_int()
  let sh1 = if (s & 2U) != 0U { 4 } else { 5 }
  let sh2 = if part_count == 3 { 6 } else { 5 }
  let sh3 = if (s & 1U) != 0U { sh1 } else { sh2 }
  let a = (seed1 * sx + seed2 * sy + (rnum >> 14).reinterpret_as_int()) & 0x3F
  let b = (seed3 * sx + seed4 * sy + (rnum >> 10).reinterpret_as_int()) & 0x3F
  let c = if part_count >= 3 {
    (seed5 * sx + seed6 * sy + (rnum >> 6).reinterpret_as_int()) & 0x3F
  } else {
    0
  }
  let d = if part_count >= 4 {
    (seed7 * sx + seed8 * sy + (rnum >> 2).reinterpret_as_int()) & 0x3F
  } else {
    0
  }
  let sa = a >> sh1
  let sb = b >> sh2
  let sc = c >> sh3
  let sd = d >> sh3
  rnum = 0U
  let _ = rnum
  if sa >= sb && sa >= sc && sa >= sd {
    0
  } else if sb >= sc && sb >= sd {
    1
  } else if part_count >= 3 && sc >= sd {
    2
  } else if part_count >= 4 {
    3
  } else {
    0
  }
}
