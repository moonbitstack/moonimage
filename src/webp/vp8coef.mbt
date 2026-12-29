// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Where sample `(x, y)` lives, with `(-1, -1)` being the top-left corner of the
/// border.
fn at(stride : Int32, x : Int32, y : Int32) -> Int32 {
  (y + 1) * stride + (x + 1)
}

///|
/// The border the specification prescribes: 129 down the left, 127 across the
/// top. The two differ because a DC prediction with no neighbours uses 128 and
/// the borders are meant to pull it towards the picture's own average, which is
/// brighter than mid-grey in practice.
fn fill_border(
  plane : FixedArray[Int32],
  stride : Int32,
  width : Int32,
  height : Int32,
) -> Unit {
  for y in -1..<height {
    plane[at(stride, -1, y)] = 129
  }
  for x in -1..<width {
    plane[at(stride, x, -1)] = 127
  }
}

///|
/// Reconstruct one macroblock: predict, then add whatever residue the entropy
/// stream carried for it.
///
/// The four-by-four path needs one extra thing the others do not. A subblock in
/// the rightmost column has no neighbour above-right inside its own macroblock,
/// and the one above-right belongs to a macroblock that has not been decoded
/// yet; the specification takes those four samples from the row above the
/// macroblock instead, for all four rows of subblocks, so they are gathered once
/// here and reused.
fn reconstruct(
  frame : Frame,
  planes : Planes,
  coeffs : FixedArray[Int32],
  modes : FixedArray[Int32],
  non_zero_y : Int32,
  non_zero_uv : Int32,
  mb_x : Int32,
  mb_y : Int32,
) -> Unit {
  let sy = planes.sy
  let sc = planes.sc
  let px = mb_x * 16
  let py = mb_y * 16
  let base = at(sy, px, py)
  let tmp : FixedArray[Int32] = FixedArray::make(16, 0)
  let block : FixedArray[Int32] = FixedArray::make(16, 0)
  let top : FixedArray[Int32] = FixedArray::make(8, 0)
  let left : FixedArray[Int32] = FixedArray::make(4, 0)
  let corner : FixedArray[Int32] = FixedArray::make(4, 0)
  for i in 0..<4 {
    corner[i] = if mb_x == frame.mb_w - 1 {
      planes.y[at(sy, px + 15, py - 1)]
    } else {
      planes.y[at(sy, px + 16 + i, py - 1)]
    }
  }
  if modes[16] < 0 {
    for n in 0..<16 {
      let bx = px + (n & 3) * 4
      let by = py + (n >> 2) * 4
      let here = at(sy, bx, by)
      for i in 0..<8 {
        top[i] = if i < 4 || bx < px + 12 {
          planes.y[here - sy + i]
        } else {
          corner[i - 4]
        }
      }
      for i in 0..<4 {
        left[i] = planes.y[here - 1 + i * sy]
      }
      predict4(modes[n], block, top, left, planes.y[here - sy - 1])
      for y in 0..<4 {
        for x in 0..<4 {
          planes.y[here + y * sy + x] = block[4 * y + x]
        }
      }
      let kind = (non_zero_y >> (30 - 2 * n)) & 3
      if kind == 3 {
        transform_one(coeffs, 16 * n, planes.y, here, sy, tmp)
      } else if kind == 2 {
        transform_ac3(coeffs, 16 * n, planes.y, here, sy)
      } else if kind == 1 {
        transform_dc(coeffs, 16 * n, planes.y, here, sy)
      }
    }
  } else {
    predict16(corner_mode(mb_x, mb_y, modes[16]), planes.y, base, sy)
    for n in 0..<16 {
      let kind = (non_zero_y >> (30 - 2 * n)) & 3
      let here = at(sy, px + (n & 3) * 4, py + (n >> 2) * 4)
      if kind == 3 {
        transform_one(coeffs, 16 * n, planes.y, here, sy, tmp)
      } else if kind == 2 {
        transform_ac3(coeffs, 16 * n, planes.y, here, sy)
      } else if kind == 1 {
        transform_dc(coeffs, 16 * n, planes.y, here, sy)
      }
    }
  }
  let chroma_x = mb_x * 8
  let chroma_y = mb_y * 8
  for plane_index in 0..<2 {
    let plane = if plane_index == 0 { planes.u } else { planes.v }
    let cb = at(sc, chroma_x, chroma_y)
    predict8(corner_mode(mb_x, mb_y, modes[17]), plane, cb, sc)
    let bits = (non_zero_uv >> (8 * plane_index)) & 0xFF
    if bits != 0 {
      for n in 0..<4 {
        let here = at(sc, chroma_x + (n & 1) * 4, chroma_y + (n >> 1) * 4)
        let offset = 256 + 64 * plane_index + 16 * n
        let kind = (bits >> (6 - 2 * n)) & 3
        if kind >= 2 {
          transform_one(coeffs, offset, plane, here, sc, tmp)
        } else if kind == 1 {
          if coeffs[offset] != 0 {
            transform_dc(coeffs, offset, plane, here, sc)
          }
        }
      }
    }
  }
}

// ---------------------------------------------------------------------------
// Filtering one macroblock

///|
/// Filter one macroblock's edges.
///
/// The macroblock edge gets the six-tap filter and one step more of limit than
/// an inner edge, because the step there is the one the eye finds. The inner
/// edges are filtered only when the block carries residue: a block that is pure
/// prediction has nothing to smooth, and filtering it would blur the very
/// pattern the predictor just drew.
fn filter_macroblock(
  frame : Frame,
  planes : Planes,
  strength : Strength,
  inner : Bool,
  mb_x : Int32,
  mb_y : Int32,
) -> Unit {
  if strength.limit == 0 {
    return
  }
  let sy = planes.sy
  let sc = planes.sc
  let base = at(sy, mb_x * 16, mb_y * 16)
  let chroma = at(sc, mb_x * 8, mb_y * 8)
  if frame.filter_type == 1 {
    if mb_x > 0 {
      filter_loop_simple(planes.y, base, 1, sy, 16, strength.limit + 4)
    }
    if inner {
      for k in 1..<4 {
        filter_loop_simple(planes.y, base + 4 * k, 1, sy, 16, strength.limit)
      }
    }
    if mb_y > 0 {
      filter_loop_simple(planes.y, base, sy, 1, 16, strength.limit + 4)
    }
    if inner {
      for k in 1..<4 {
        filter_loop_simple(
          planes.y,
          base + 4 * k * sy,
          sy,
          1,
          16,
          strength.limit,
        )
      }
    }
  } else {
    let outer = strength.limit + 4
    if mb_x > 0 {
      filter_loop6(
        planes.y,
        base,
        1,
        sy,
        16,
        outer,
        strength.ilevel,
        strength.hev,
      )
      filter_loop6(
        planes.u,
        chroma,
        1,
        sc,
        8,
        outer,
        strength.ilevel,
        strength.hev,
      )
      filter_loop6(
        planes.v,
        chroma,
        1,
        sc,
        8,
        outer,
        strength.ilevel,
        strength.hev,
      )
    }
    if inner {
      for k in 1..<4 {
        filter_loop4(
          planes.y,
          base + 4 * k,
          1,
          sy,
          16,
          strength.limit,
          strength.ilevel,
          strength.hev,
        )
      }
      // Chroma is eight wide, so it has one inner edge and not three.
      filter_loop4(
        planes.u,
        chroma + 4,
        1,
        sc,
        8,
        strength.limit,
        strength.ilevel,
        strength.hev,
      )
      filter_loop4(
        planes.v,
        chroma + 4,
        1,
        sc,
        8,
        strength.limit,
        strength.ilevel,
        strength.hev,
      )
    }
    if mb_y > 0 {
      filter_loop6(
        planes.y,
        base,
        sy,
        1,
        16,
        outer,
        strength.ilevel,
        strength.hev,
      )
      filter_loop6(
        planes.u,
        chroma,
        sc,
        1,
        8,
        outer,
        strength.ilevel,
        strength.hev,
      )
      filter_loop6(
        planes.v,
        chroma,
        sc,
        1,
        8,
        outer,
        strength.ilevel,
        strength.hev,
      )
    }
    if inner {
      for k in 1..<4 {
        filter_loop4(
          planes.y,
          base + 4 * k * sy,
          sy,
          1,
          16,
          strength.limit,
          strength.ilevel,
          strength.hev,
        )
      }
      filter_loop4(
        planes.u,
        chroma + 4 * sc,
        sc,
        1,
        8,
        strength.limit,
        strength.ilevel,
        strength.hev,
      )
      filter_loop4(
        planes.v,
        chroma + 4 * sc,
        sc,
        1,
        8,
        strength.limit,
        strength.ilevel,
        strength.hev,
      )
    }
  }
}

// ---------------------------------------------------------------------------
// Residuals
