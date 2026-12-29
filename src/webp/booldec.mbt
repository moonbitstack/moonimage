// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Walk the mode tree, one bit per interior node.
fn read_submode(coder : Coder, probs : Array[Int32], base : Int32) -> Int32 {
  let mut node = mode_tree[coder.bit(probs[base])]
  while node > 0 {
    node = mode_tree[2 * node + coder.bit(probs[base + node])]
  }
  -node
}

///|
/// A macroblock's modes: its segment, whether it is coded as sixteen four-by-four
/// blocks, the sixteen modes for those or the one for the whole, and the chroma
/// mode.
///
/// The two contexts are arrays because a mode's neighbours are modes: `top`
/// holds four per macroblock column and is rewritten as each row of subblocks is
/// read, so the second row is predicted from the first and not from the
/// macroblock above; `left` holds four and is rewritten as the row of
/// macroblocks advances. Getting that wrong decodes the first row of subblocks
/// correctly and the rest of them as noise, which is what the comments here are
/// for.
fn read_modes(
  coder : Coder,
  frame : Frame,
  top : FixedArray[Int32],
  left : FixedArray[Int32],
  mb_x : Int32,
  modes : FixedArray[Int32],
) -> Unit {
  let mut segment = 0
  if frame.use_segment && frame.update_map {
    segment = if coder.bit(frame.segment_probs[0]) == 0 {
      coder.bit(frame.segment_probs[1])
    } else {
      coder.bit(frame.segment_probs[2]) + 2
    }
  }
  let skip = if frame.use_skip { coder.bit(frame.skip_prob) } else { 0 }
  if coder.bit(145) == 0 {
    for y in 0..<4 {
      let mut mode = left[y]
      for x in 0..<4 {
        mode = read_submode(
          coder,
          bmode_probs,
          (top[4 * mb_x + x] * 10 + mode) * 9,
        )
        top[4 * mb_x + x] = mode
        modes[4 * y + x] = mode
      }
      left[y] = mode
    }
    modes[16] = -1 // not a sixteen-by-sixteen block
  } else {
    let mode = if coder.bit(156) == 1 {
      if coder.bit(128) == 1 {
        1
      } else {
        3
      }
    } else if coder.bit(163) == 1 {
      2
    } else {
      0
    }
    for x in 0..<4 {
      top[4 * mb_x + x] = mode
    }
    for y in 0..<4 {
      left[y] = mode
    }
    modes[16] = mode
  }
  modes[17] = if coder.bit(142) == 0 {
    0
  } else if coder.bit(114) == 0 {
    2
  } else if coder.bit(183) == 1 {
    1
  } else {
    3
  }
  modes[18] = skip
  modes[19] = segment
}

// ---------------------------------------------------------------------------
// Coefficients

///|
/// The scan order: where each step of the run-length code lands in the block.
let zigzag : Array[Int32] = [
  0, 1, 4, 8, 5, 2, 3, 6, 9, 12, 13, 10, 7, 11, 14, 15,
]

///|
/// The probabilities of the category bits, one table per category.
let cat3 : Array[Int32] = [173, 148, 140]

///|
let cat4 : Array[Int32] = [176, 155, 140, 135]

///|
let cat5 : Array[Int32] = [180, 157, 141, 134, 130]

///|
let cat6 : Array[Int32] = [
  254, 254, 243, 230, 196, 177, 153, 140, 133, 130, 129,
]

///|
/// A coefficient larger than one, whose magnitude is coded in one of four
/// lengths: two to four, five to six, seven to ten, then a run of category bits.
fn read_large(coder : Coder, probs : FixedArray[Int32], base : Int32) -> Int32 {
  if coder.bit(probs[base + 3]) == 0 {
    if coder.bit(probs[base + 4]) == 0 {
      2
    } else {
      3 + coder.bit(probs[base + 5])
    }
  } else if coder.bit(probs[base + 6]) == 0 {
    if coder.bit(probs[base + 7]) == 0 {
      5 + coder.bit(159)
    } else {
      7 + 2 * coder.bit(165) + coder.bit(145)
    }
  } else {
    let high = coder.bit(probs[base + 8])
    let low = coder.bit(probs[base + 9 + high])
    let category = 2 * high + low
    let table = if category == 0 {
      cat3
    } else if category == 1 {
      cat4
    } else if category == 2 {
      cat5
    } else {
      cat6
    }
    let mut value = 0
    for probability in table {
      value = value + value + coder.bit(probability)
    }
    value + 3 + (8 << category)
  }
}

///|
/// Where one block's coefficient probabilities start: by block type, band and
/// context, eleven tokens each.
fn probability_base(kind : Int32, band : Int32, context : Int32) -> Int32 {
  ((kind * 8 + band) * 3 + context) * 11
}

///|
/// Read one four-by-four block's coefficients from scan position `first`, and
/// answer the position after the last non-zero one.
///
/// The stream is a run-length code over the scan: a bit says whether another
/// coefficient follows, another says whether this one is zero, and the rest says
/// how big it is and with what sign. The context for the first bit is 0, 1 or 2
/// — was the previous coefficient zero, one, or larger — and it follows the
/// stream into the next band.
fn read_coefficients(
  coder : Coder,
  frame : Frame,
  kind : Int32,
  context : Int32,
  dc : Int32,
  ac : Int32,
  first : Int32,
  out : FixedArray[Int32],
  base : Int32,
) -> Int32 {
  let mut n = first
  let mut offset = probability_base(kind, bands[n], context)
  while n < 16 {
    if coder.bit(frame.probs[offset]) == 0 {
      return n
    }
    while coder.bit(frame.probs[offset + 1]) == 0 {
      n = n + 1
      if n == 16 {
        return 16
      }
      offset = probability_base(kind, bands[n], 0)
    }
    let next = probability_base(kind, bands[n + 1], 0)
    let mut value = 1
    if coder.bit(frame.probs[offset + 2]) == 1 {
      value = read_large(coder, frame.probs, offset)
      offset = next + 22 // context two: the previous coefficient was large
    } else {
      offset = next + 11 // context one: the previous coefficient was one
    }
    if coder.flag() == 1 {
      value = -value
    }
    out[base + zigzag[n]] = value * (if n > 0 { ac } else { dc })
    n = n + 1
  }
  16
}

// ---------------------------------------------------------------------------
// Transforms

///|
/// The two constants of VP8's transform in 16.16 — half, and √3/2 — with the
/// rounding of the reference folded into the first, which is why it adds its
/// argument back.
fn mul1(value : Int32) -> Int32 {
  value + ((value * 20091) >> 16)
}

///|
fn mul2(value : Int32) -> Int32 {
  (value * 35468) >> 16
}

///|
/// Add a residual to one sample, clamped to a byte.
fn store(
  plane : FixedArray[Int32],
  base : Int32,
  stride : Int32,
  x : Int32,
  y : Int32,
  delta : Int32,
) -> Unit {
  let at = base + y * stride + x
  plane[at] = clamp(plane[at] + delta, 0, 255)
}

///|
/// The inverse four-by-four transform: a butterfly down the columns, then one
/// across the rows, with the rounder of the last pass folded into the DC.
fn transform_one(
  coeffs : FixedArray[Int32],
  at : Int32,
  plane : FixedArray[Int32],
  base : Int32,
  stride : Int32,
  tmp : FixedArray[Int32],
) -> Unit {
  for i in 0..<4 {
    let a = coeffs[at + i] + coeffs[at + 8 + i]
    let b = coeffs[at + i] - coeffs[at + 8 + i]
    let c = mul2(coeffs[at + 4 + i]) - mul1(coeffs[at + 12 + i])
    let d = mul1(coeffs[at + 4 + i]) + mul2(coeffs[at + 12 + i])
    tmp[4 * i] = a + d
    tmp[4 * i + 1] = b + c
    tmp[4 * i + 2] = b - c
    tmp[4 * i + 3] = a - d
  }
  for i in 0..<4 {
    let dc = tmp[i] + 4
    let a = dc + tmp[8 + i]
    let b = dc - tmp[8 + i]
    let c = mul2(tmp[4 + i]) - mul1(tmp[12 + i])
    let d = mul1(tmp[4 + i]) + mul2(tmp[12 + i])
    store(plane, base, stride, 0, i, (a + d) >> 3)
    store(plane, base, stride, 1, i, (b + c) >> 3)
    store(plane, base, stride, 2, i, (b - c) >> 3)
    store(plane, base, stride, 3, i, (a - d) >> 3)
  }
}

///|
/// The transform of a block whose only non-zero coefficients are the DC, the
/// first horizontal and the first vertical: the common case, and worth not
/// running the whole butterfly for.
fn transform_ac3(
  coeffs : FixedArray[Int32],
  at : Int32,
  plane : FixedArray[Int32],
  base : Int32,
  stride : Int32,
) -> Unit {
  let dc = coeffs[at] + 4
  let c4 = mul2(coeffs[at + 4])
  let d4 = mul1(coeffs[at + 4])
  let c1 = mul2(coeffs[at + 1])
  let d1 = mul1(coeffs[at + 1])
  let r0 = dc + d4
  let r1 = dc + c4
  let r2 = dc - c4
  let r3 = dc - d4
  store(plane, base, stride, 0, 0, (r0 + d1) >> 3)
  store(plane, base, stride, 1, 0, (r0 + c1) >> 3)
  store(plane, base, stride, 2, 0, (r0 - c1) >> 3)
  store(plane, base, stride, 3, 0, (r0 - d1) >> 3)
  store(plane, base, stride, 0, 1, (r1 + d1) >> 3)
  store(plane, base, stride, 1, 1, (r1 + c1) >> 3)
  store(plane, base, stride, 2, 1, (r1 - c1) >> 3)
  store(plane, base, stride, 3, 1, (r1 - d1) >> 3)
  store(plane, base, stride, 0, 2, (r2 + d1) >> 3)
  store(plane, base, stride, 1, 2, (r2 + c1) >> 3)
  store(plane, base, stride, 2, 2, (r2 - c1) >> 3)
  store(plane, base, stride, 3, 2, (r2 - d1) >> 3)
  store(plane, base, stride, 0, 3, (r3 + d1) >> 3)
  store(plane, base, stride, 1, 3, (r3 + c1) >> 3)
  store(plane, base, stride, 2, 3, (r3 - c1) >> 3)
  store(plane, base, stride, 3, 3, (r3 - d1) >> 3)
}

///|
/// A block that is one flat value.
fn transform_dc(
  coeffs : FixedArray[Int32],
  at : Int32,
  plane : FixedArray[Int32],
  base : Int32,
  stride : Int32,
) -> Unit {
  let dc = (coeffs[at] + 4) >> 3
  for y in 0..<4 {
    for x in 0..<4 {
      store(plane, base, stride, x, y, dc)
    }
  }
}

///|
/// The second-order transform over the sixteen DCs of a sixteen-by-sixteen
/// block: a Walsh-Hadamard, which is what lets those sixteen numbers be coded as
/// a block of their own, at a coarser quantiser, instead of being spread across
/// the sixteen they belong to.
fn transform_wht(dc : FixedArray[Int32], coeffs : FixedArray[Int32]) -> Unit {
  let tmp : Array[Int32] = Array::make(16, 0)
  for i in 0..<4 {
    let a0 = dc[i] + dc[12 + i]
    let a1 = dc[4 + i] + dc[8 + i]
    let a2 = dc[4 + i] - dc[8 + i]
    let a3 = dc[i] - dc[12 + i]
    tmp[i] = a0 + a1
    tmp[8 + i] = a0 - a1
    tmp[4 + i] = a3 + a2
    tmp[12 + i] = a3 - a2
  }
  for i in 0..<4 {
    let zero = tmp[4 * i] + 3
    let a0 = zero + tmp[4 * i + 3]
    let a1 = tmp[4 * i + 1] + tmp[4 * i + 2]
    let a2 = tmp[4 * i + 1] - tmp[4 * i + 2]
    let a3 = zero - tmp[4 * i + 3]
    coeffs[64 * i] = (a0 + a1) >> 3
    coeffs[64 * i + 16] = (a3 + a2) >> 3
    coeffs[64 * i + 32] = (a0 - a1) >> 3
    coeffs[64 * i + 48] = (a3 - a2) >> 3
  }
}

// ---------------------------------------------------------------------------
// Prediction
