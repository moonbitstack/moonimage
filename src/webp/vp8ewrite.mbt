// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// One macroblock's residue: transformed, quantised, and then written both to
/// the token partition and back into the picture the next macroblock predicts
/// from.
fn encode_residual(
  frame : Frame,
  planes : Planes,
  source_y : FixedArray[Int32],
  source_u : FixedArray[Int32],
  source_v : FixedArray[Int32],
  coeffs : FixedArray[Int32],
  modes : FixedArray[Int32],
  tokens : BoolWriter,
  nz_top : FixedArray[Int32],
  nz_dc_top : FixedArray[Int32],
  nz_left : FixedArray[Int32],
  mb_x : Int32,
  mb_y : Int32,
) -> Unit {
  let sy = planes.sy
  let sc = planes.sc
  let px = mb_x * 16
  let py = mb_y * 16
  let wide = frame.mb_w * 16
  let narrow = frame.mb_w * 8
  for i in 0..<384 {
    coeffs[i] = 0
  }
  let residual : FixedArray[Int32] = FixedArray::make(16, 0)
  let transformed : FixedArray[Int32] = FixedArray::make(256, 0)
  for n in 0..<16 {
    let bx = px + (n & 3) * 4
    let by = py + (n >> 2) * 4
    let here = at(sy, bx, by)
    for row in 0..<4 {
      for column in 0..<4 {
        residual[row * 4 + column] = source_y[(by + row) * wide + bx + column] -
          planes.y[here + row * sy + column]
      }
    }
    forward4x4(residual, transformed, 16 * n)
  }
  // The sixteen averages, which travel as a block of their own at a coarser
  // step: a picture whose light changes slowly has almost nothing in them.
  let dc : FixedArray[Int32] = FixedArray::make(16, 0)
  for n in 0..<16 {
    dc[n] = transformed[16 * n]
  }
  forward_wht(dc)
  let dc_levels : FixedArray[Int32] = FixedArray::make(16, 0)
  let dc_values : FixedArray[Int32] = FixedArray::make(16, 0)
  for i in 0..<16 {
    let step = if i == 0 { frame.y2dc[0] } else { frame.y2ac[0] }
    dc_levels[i] = quantise(dc[i], step)
    dc_values[i] = dc_levels[i] * step
  }
  let context = nz_dc_top[mb_x] + nz_left[1]
  let nz_dc = write_coefficients(tokens, frame, 1, context, dc_levels, 0, 0)
  let non_zero_dc = if nz_dc > 0 { 1 } else { 0 }
  nz_dc_top[mb_x] = non_zero_dc
  nz_left[1] = non_zero_dc
  if nz_dc > 1 {
    transform_wht(dc_values, coeffs)
  } else {
    let flat = (dc_values[0] + 3) >> 3
    for i in 0..<16 {
      coeffs[16 * i] = flat
    }
  }
  // The sixteen luma blocks, whose DC came from the block above.
  let old = nz_top[mb_x]
  let mut tnz = old & 0x0F
  let mut lnz = nz_left[0] & 0x0F
  let mut non_zero_y = 0
  let levels : FixedArray[Int32] = FixedArray::make(16, 0)
  for y in 0..<4 {
    let mut l = lnz & 1
    let mut bits = 0
    for x in 0..<4 {
      let block = 4 * y + x
      for k in 0..<16 {
        levels[k] = 0
      }
      for k in 1..<16 {
        let level = quantise(transformed[16 * block + k], frame.y1ac[0])
        levels[k] = level
        coeffs[16 * block + k] = level * frame.y1ac[0]
      }
      let nz = write_coefficients(tokens, frame, 0, l + (tnz & 1), levels, 0, 1)
      l = if nz > 1 { 1 } else { 0 }
      tnz = (tnz >> 1) | (l << 7)
      bits = (bits << 2) |
        (if nz > 3 {
          3
        } else if nz > 1 {
          2
        } else if coeffs[16 * block] != 0 {
          1
        } else {
          0
        })
    }
    tnz = tnz >> 4
    lnz = (lnz >> 1) | (l << 7)
    non_zero_y = (non_zero_y << 8) | bits
  }
  let mut top_out = tnz
  let mut left_out = lnz >> 4
  // The two chroma planes, four blocks each, coded from their own averages.
  let mut non_zero_uv = 0
  for plane_index in 0..<2 {
    let plane = if plane_index == 0 { planes.u } else { planes.v }
    let source = if plane_index == 0 { source_u } else { source_v }
    let base = at(sc, mb_x * 8, mb_y * 8)
    predict8(corner_mode(mb_x, mb_y, modes[17]), plane, base, sc)
    let mut ctnz = (old >> (4 + 2 * plane_index)) & 3
    let mut clnz = (nz_left[0] >> (4 + 2 * plane_index)) & 3
    let mut bits = 0
    for y in 0..<2 {
      let mut l = clnz & 1
      for x in 0..<2 {
        let block = 2 * y + x
        let offset = 256 + 64 * plane_index + 16 * block
        let here = at(sc, mb_x * 8 + x * 4, mb_y * 8 + y * 4)
        for row in 0..<4 {
          for column in 0..<4 {
            residual[row * 4 + column] = source[(mb_y * 8 + y * 4 + row) *
              narrow +
              mb_x * 8 +
              x * 4 +
              column] -
              plane[here + row * sc + column]
          }
        }
        forward4x4(residual, transformed, 0)
        for k in 0..<16 {
          levels[k] = 0
        }
        for k in 0..<16 {
          let step = if k == 0 { frame.uvdc[0] } else { frame.uvac[0] }
          let level = quantise(transformed[k], step)
          levels[k] = level
          coeffs[offset + k] = level * step
        }
        let nz = write_coefficients(
          tokens,
          frame,
          2,
          l + (ctnz & 1),
          levels,
          0,
          0,
        )
        l = if nz > 0 { 1 } else { 0 }
        ctnz = (ctnz >> 1) | (l << 3)
        bits = (bits << 2) |
          (if nz > 3 {
            3
          } else if nz > 1 {
            2
          } else if coeffs[offset] != 0 {
            1
          } else {
            0
          })
      }
      ctnz = ctnz >> 2
      clnz = (clnz >> 1) | (l << 5)
    }
    non_zero_uv = non_zero_uv | (bits << (8 * plane_index))
    // The four bits of this plane's context live above the luma's four in the
    // same two words, which is how the reader carries them from one macroblock
    // to the next.
    top_out = top_out | (ctnz << 4 << (2 * plane_index))
    left_out = left_out | ((clnz & 0xF0) << (2 * plane_index))
  }
  nz_top[mb_x] = top_out
  nz_left[0] = left_out
  reconstruct(frame, planes, coeffs, modes, non_zero_y, non_zero_uv, mb_x, mb_y)
}
