// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// An eight-by-eight chroma prediction.
fn predict8(
  mode : Int32,
  plane : FixedArray[Int32],
  base : Int32,
  stride : Int32,
) -> Unit {
  if mode == 4 {
    // No row above: the DC comes from the column to the left alone.
    let mut dc = 4
    for j in 0..<8 {
      dc = dc + plane[base - 1 + j * stride]
    }
    let value = dc >> 3
    for y in 0..<8 {
      for x in 0..<8 {
        plane[base + y * stride + x] = value
      }
    }
  } else if mode == 5 {
    // No column to the left: the DC comes from the row above alone.
    let mut dc = 4
    for j in 0..<8 {
      dc = dc + plane[base - stride + j]
    }
    let value = dc >> 3
    for y in 0..<8 {
      for x in 0..<8 {
        plane[base + y * stride + x] = value
      }
    }
  } else if mode == 6 {
    for y in 0..<8 {
      for x in 0..<8 {
        plane[base + y * stride + x] = 128
      }
    }
  } else if mode == 0 {
    let mut dc = 8
    for j in 0..<8 {
      dc = dc + plane[base - 1 + j * stride] + plane[base - stride + j]
    }
    let value = dc >> 4
    for y in 0..<8 {
      for x in 0..<8 {
        plane[base + y * stride + x] = value
      }
    }
  } else if mode == 1 {
    for y in 0..<8 {
      let left = plane[base - 1 + y * stride]
      for x in 0..<8 {
        plane[base + y * stride + x] = clamp(
          left + plane[base - stride + x] - plane[base - stride - 1],
          0,
          255,
        )
      }
    }
  } else if mode == 2 {
    for y in 0..<8 {
      for x in 0..<8 {
        plane[base + y * stride + x] = plane[base - stride + x]
      }
    }
  } else {
    for y in 0..<8 {
      let left = plane[base - 1 + y * stride]
      for x in 0..<8 {
        plane[base + y * stride + x] = left
      }
    }
  }
}

// ---------------------------------------------------------------------------
// The loop filter

///|
fn distance(a : Int32, b : Int32) -> Int32 {
  let d = a - b
  if d < 0 {
    -d
  } else {
    d
  }
}

///|
fn signed_clip(value : Int32) -> Int32 {
  clamp(value, -16, 15)
}

///|
/// A small correction across an edge: two samples either side moved towards each
/// other by a quarter of their disagreement, limited to sixteen.
fn filter2(plane : FixedArray[Int32], at : Int32, step : Int32) -> Unit {
  let p1 = plane[at - 2 * step]
  let p0 = plane[at - step]
  let q0 = plane[at]
  let q1 = plane[at + step]
  let a = 3 * (q0 - p0) + clamp(p1 - q1, -128, 127)
  let a1 = signed_clip((a + 4) >> 3)
  let a2 = signed_clip((a + 3) >> 3)
  plane[at - step] = clamp(p0 + a2, 0, 255)
  plane[at] = clamp(q0 - a1, 0, 255)
}

///|
/// Four samples either side of an inner edge, where there is no sample beyond
/// the two that are changed.
fn filter4(plane : FixedArray[Int32], at : Int32, step : Int32) -> Unit {
  let p1 = plane[at - 2 * step]
  let p0 = plane[at - step]
  let q0 = plane[at]
  let q1 = plane[at + step]
  let a = 3 * (q0 - p0)
  let a1 = signed_clip((a + 4) >> 3)
  let a2 = signed_clip((a + 3) >> 3)
  let a3 = (a1 + 1) >> 1
  plane[at - 2 * step] = clamp(p1 + a3, 0, 255)
  plane[at - step] = clamp(p0 + a2, 0, 255)
  plane[at] = clamp(q0 - a1, 0, 255)
  plane[at + step] = clamp(q1 - a3, 0, 255)
}

///|
/// Six samples either side of a macroblock edge, where there is room for the
/// full filter.
fn filter6(plane : FixedArray[Int32], at : Int32, step : Int32) -> Unit {
  let p2 = plane[at - 3 * step]
  let p1 = plane[at - 2 * step]
  let p0 = plane[at - step]
  let q0 = plane[at]
  let q1 = plane[at + step]
  let q2 = plane[at + 2 * step]
  let a = clamp(3 * (q0 - p0) + clamp(p1 - q1, -128, 127), -128, 127)
  let a1 = (27 * a + 63) >> 7
  let a2 = (18 * a + 63) >> 7
  let a3 = (9 * a + 63) >> 7
  plane[at - 3 * step] = clamp(p2 + a3, 0, 255)
  plane[at - 2 * step] = clamp(p1 + a2, 0, 255)
  plane[at - step] = clamp(p0 + a1, 0, 255)
  plane[at] = clamp(q0 - a1, 0, 255)
  plane[at + step] = clamp(q1 - a2, 0, 255)
  plane[at + 2 * step] = clamp(q2 - a3, 0, 255)
}

///|
/// Whether the edge is worth touching at all: is there a step across it, and is
/// the neighbourhood smooth enough that the step is a quantisation artefact
/// rather than a real edge? A real edge is left alone, which is the whole point
/// of the filter being conditional.
fn needs_filter(
  plane : FixedArray[Int32],
  at : Int32,
  step : Int32,
  t : Int32,
) -> Bool {
  let p1 = plane[at - 2 * step]
  let p0 = plane[at - step]
  let q0 = plane[at]
  let q1 = plane[at + step]
  4 * distance(p0, q0) + distance(p1, q1) <= t
}

///|
fn needs_filter2(
  plane : FixedArray[Int32],
  at : Int32,
  step : Int32,
  t : Int32,
  it : Int32,
) -> Bool {
  let p3 = plane[at - 4 * step]
  let p2 = plane[at - 3 * step]
  let p1 = plane[at - 2 * step]
  let p0 = plane[at - step]
  let q0 = plane[at]
  let q1 = plane[at + step]
  let q2 = plane[at + 2 * step]
  let q3 = plane[at + 3 * step]
  if 4 * distance(p0, q0) + distance(p1, q1) > t {
    return false
  }
  distance(p3, p2) <= it &&
  distance(p2, p1) <= it &&
  distance(p1, p0) <= it &&
  distance(q3, q2) <= it &&
  distance(q2, q1) <= it &&
  distance(q1, q0) <= it
}

///|
/// Whether a high-variance edge runs alongside: if it does, the six-tap filter
/// would smear it and the two-tap one is used instead.
fn high_edge(
  plane : FixedArray[Int32],
  at : Int32,
  step : Int32,
  thresh : Int32,
) -> Bool {
  let p1 = plane[at - 2 * step]
  let p0 = plane[at - step]
  let q0 = plane[at]
  let q1 = plane[at + step]
  distance(p1, p0) > thresh || distance(q1, q0) > thresh
}

///|
/// Filter `size` samples along one edge, the full six-tap variant.
fn filter_loop6(
  plane : FixedArray[Int32],
  at : Int32,
  across : Int32,
  down : Int32,
  size : Int32,
  thresh : Int32,
  inner : Int32,
  hev : Int32,
) -> Unit {
  let t = 2 * thresh + 1
  for i in 0..<size {
    let p = at + i * down
    if needs_filter2(plane, p, across, t, inner) {
      if high_edge(plane, p, across, hev) {
        filter2(plane, p, across)
      } else {
        filter6(plane, p, across)
      }
    }
  }
}

///|
/// Filter `size` samples along an inner edge, the four-tap variant.
fn filter_loop4(
  plane : FixedArray[Int32],
  at : Int32,
  across : Int32,
  down : Int32,
  size : Int32,
  thresh : Int32,
  inner : Int32,
  hev : Int32,
) -> Unit {
  let t = 2 * thresh + 1
  for i in 0..<size {
    let p = at + i * down
    if needs_filter2(plane, p, across, t, inner) {
      if high_edge(plane, p, across, hev) {
        filter2(plane, p, across)
      } else {
        filter4(plane, p, across)
      }
    }
  }
}

///|
/// Filter `size` samples with the simple two-tap filter, which only ever moves
/// the two samples either side of the edge.
fn filter_loop_simple(
  plane : FixedArray[Int32],
  at : Int32,
  across : Int32,
  down : Int32,
  size : Int32,
  thresh : Int32,
) -> Unit {
  let t = 2 * thresh + 1
  for i in 0..<size {
    let p = at + i * down
    if needs_filter(plane, p, across, t) {
      filter2(plane, p, across)
    }
  }
}

// ---------------------------------------------------------------------------
// Reconstruction

///|
/// One macroblock's filter strength, worked out once per segment and block size.
priv struct Strength {
  limit : Int32
  ilevel : Int32
  hev : Int32
}

///|
/// The strength for one segment and one block size, from the header's level, the
/// segment's own adjustment, and the block-size adjustment.
///
/// Sharpness lowers the inner level and caps it at `9 - sharpness`, which is why
/// a sharp setting filters the block edges but barely touches the inner ones.
fn strength_for(frame : Frame, segment : Int32, i4x4 : Bool) -> Strength {
  let base = if frame.use_segment {
    if frame.absolute_delta {
      frame.segment_filter[segment]
    } else {
      frame.segment_filter[segment] + frame.filter_level
    }
  } else {
    frame.filter_level
  }
  let mut level = base
  if frame.use_lf_delta {
    level = level + frame.ref_lf_delta[0]
    if i4x4 {
      level = level + frame.mode_lf_delta[0]
    }
  }
  level = clamp(level, 0, 63)
  if level == 0 {
    return { limit: 0, ilevel: 0, hev: 0, }
  }
  let mut ilevel = level
  if frame.sharpness > 0 {
    if frame.sharpness > 4 {
      ilevel = ilevel >> 2
    } else {
      ilevel = ilevel >> 1
    }
    let ceiling = 9 - frame.sharpness
    if ilevel > ceiling {
      ilevel = ceiling
    }
  }
  if ilevel < 1 {
    ilevel = 1
  }
  {
    limit: 2 * level + ilevel,
    ilevel,
    hev: if level >= 40 {
      2
    } else if level >= 15 {
      1
    } else {
      0
    },
  }
}

///|
/// The planes the frame is reconstructed on, each already carrying a row above
/// and a column to the left of border samples.
priv struct Planes {
  y : FixedArray[Int32]
  u : FixedArray[Int32]
  v : FixedArray[Int32]
  sy : Int32
  sc : Int32
}
