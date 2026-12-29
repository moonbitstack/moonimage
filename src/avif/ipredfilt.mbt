// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// The block predicted from the edges.
///
/// `angle` carries three things in one integer, as the format packs them: the
/// angle itself in the low nine bits, whether the block is small enough for the
/// smoothing strength in bit nine, and whether the edge may be filtered at all
/// in bit ten. The zones are chosen from the angle, the way a caller of the
/// reference picks the predictor: below ninety is the first, between the first
/// and the second, above a hundred and eighty the third.
pub fn predict(
  dst : FixedArray[Byte],
  stride : Int32,
  edges : FixedArray[Byte],
  corner : Int32,
  width : Int32,
  height : Int32,
  mode : Int32,
  angle_in : Int32,
) -> Unit {
  if width <= 0 || height <= 0 {
    return
  }
  let is_sm = ((angle_in >> 9) & 1) == 1
  let may_filter = angle_in >> 10 != 0
  let angle = angle_in & 511
  if mode == dc_128_pred {
    // Neither edge is available, so the block is flat mid-grey.
    splat(dst, stride, width, height, 128)
    return
  }
  if mode == top_dc_pred {
    let mut sum = width / 2
    for i in 0..<width {
      sum = sum + edges[corner + 1 + i].to_int()
    }
    splat(dst, stride, width, height, sum / width)
    return
  }
  if mode == left_dc_pred {
    let mut sum = height / 2
    for i in 0..<height {
      sum = sum + edges[corner - 1 - i].to_int()
    }
    splat(dst, stride, width, height, sum / height)
    return
  }
  if mode == filter_pred {
    filter_intra(dst, stride, edges, corner, width, height, angle)
    return
  }
  if mode == dc_pred {
    splat(dst, stride, width, height, dc_value(edges, corner, width, height))
    return
  }
  if mode == vert_pred {
    for y in 0..<height {
      for x in 0..<width {
        dst[y * stride + x] = edges[corner + 1 + x]
      }
    }
    return
  }
  if mode == hor_pred {
    for y in 0..<height {
      for x in 0..<width {
        dst[y * stride + x] = edges[corner - 1 - y]
      }
    }
    return
  }
  if mode == paeth_pred {
    let topleft = edges[corner].to_int()
    for y in 0..<height {
      let left = edges[corner - 1 - y].to_int()
      for x in 0..<width {
        let top = edges[corner + 1 + x].to_int()
        let base = left + top - topleft
        let to_left = if base > left { base - left } else { left - base }
        let to_top = if base > top { base - top } else { top - base }
        let to_corner = if base > topleft {
          base - topleft
        } else {
          topleft - base
        }
        let pick = if to_left <= to_top && to_left <= to_corner {
          left
        } else if to_top <= to_corner {
          top
        } else {
          topleft
        }
        dst[y * stride + x] = pick.to_byte()
      }
    }
    return
  }
  if mode == smooth_pred || mode == smooth_v_pred || mode == smooth_h_pred {
    let right = edges[corner + width].to_int()
    let bottom = edges[corner - height].to_int()
    for y in 0..<height {
      for x in 0..<width {
        let horizontal = smooth_weights[width + x]
        let vertical = smooth_weights[height + y]
        let value = if mode == smooth_pred {
          (
            vertical * edges[corner + 1 + x].to_int() +
            (256 - vertical) * bottom +
            horizontal * edges[corner - 1 - y].to_int() +
            (256 - horizontal) * right +
            256
          ) >>
          9
        } else if mode == smooth_v_pred {
          (
            vertical * edges[corner + 1 + x].to_int() +
            (256 - vertical) * bottom +
            128
          ) >>
          8
        } else {
          (
            horizontal * edges[corner - 1 - y].to_int() +
            (256 - horizontal) * right +
            128
          ) >>
          8
        }
        dst[y * stride + x] = value.to_byte()
      }
    }
    return
  }
  if angle < 90 {
    predict_z1(
      dst, stride, edges, corner, width, height, angle, is_sm, may_filter,
    )
  } else if angle < 180 {
    predict_z2(
      dst, stride, edges, corner, width, height, angle, is_sm, may_filter,
    )
  } else {
    predict_z3(
      dst, stride, edges, corner, width, height, angle, is_sm, may_filter,
    )
  }
}

///|
/// The five-tap filter that predicts a block from the row above it and the two
/// samples to its left, four pixels across and two down at a time.
///
/// Each group of four by two is filtered from the row above it and the two
/// samples at its left, and the group's own output becomes that edge for the
/// group to its right and for the pair of rows below: the block is predicted in
/// a raster of small squares rather than from one edge all the way down. The
/// first pair of rows reads the frame's edge; every later one reads the rows
/// this function has already written.
fn filter_intra(
  dst : FixedArray[Byte],
  stride : Int32,
  edges : FixedArray[Byte],
  corner : Int32,
  width : Int32,
  height : Int32,
  filter_index : Int32,
) -> Unit {
  let taps = filter_intra_taps
  let f = (filter_index & 7) * 64
  let mut y = 0
  while y < height {
    let mut x = 0
    while x < width {
      let p0 = if y == 0 {
        edges[corner + x].to_int()
      } else {
        dst[(y - 1) * stride + x - 1].to_int()
      }
      let p = FixedArray::make(4, 0)
      for i in 0..<4 {
        p[i] = if y == 0 {
          edges[corner + 1 + x + i].to_int()
        } else {
          dst[(y - 1) * stride + x + i].to_int()
        }
      }
      let p5 = if x == 0 {
        edges[corner - 1 - y].to_int()
      } else {
        dst[y * stride + x - 1].to_int()
      }
      let p6 = if x == 0 {
        edges[corner - 2 - y].to_int()
      } else {
        dst[(y + 1) * stride + x - 1].to_int()
      }
      let mut at = f
      for yy in 0..<2 {
        for xx in 0..<4 {
          let acc = taps[at] * p0 +
            taps[at + 8] * p[0] +
            taps[at + 16] * p[1] +
            taps[at + 24] * p[2] +
            taps[at + 32] * p[3] +
            taps[at + 40] * p5 +
            taps[at + 48] * p6
          dst[(y + yy) * stride + x + xx] = iclip((acc + 8) >> 4, 0, 255).to_byte()
          at = at + 1
        }
      }
      x = x + 4
    }
    y = y + 2
  }
}

///|
/// The first quarter: everything is read from the row above, walking right as
/// the block is walked down.
fn predict_z1(
  dst : FixedArray[Byte],
  stride : Int32,
  edges : FixedArray[Byte],
  corner : Int32,
  width : Int32,
  height : Int32,
  angle : Int32,
  is_sm : Bool,
  may_filter : Bool,
) -> Unit {
  let mut dx = dr_derivative[angle >> 1]
  let top : FixedArray[Byte] = FixedArray::make(128, b'\x00')
  let mut max_base_x = width + imin(width, height) - 1
  let use_upsample = may_filter && upsample(width + height, 90 - angle, is_sm)
  if use_upsample {
    // The edge is doubled, starting one sample before the corner so that the
    // first interpolated sample has a neighbour on its left.
    upsample_edge(
      top,
      0,
      width + height,
      edges,
      corner,
      -1,
      width + imin(width, height),
    )
    max_base_x = 2 * (width + height) - 2
    dx = dx << 1
  } else {
    let strength = if may_filter {
      filter_strength(width + height, 90 - angle, is_sm)
    } else {
      0
    }
    if strength != 0 {
      filter_edge(
        top,
        0,
        width + height,
        0,
        width + height,
        edges,
        corner + 1,
        -1,
        width + imin(width, height),
        strength,
      )
      max_base_x = width + height - 1
    } else {
      for i in 0..<(max_base_x + 1) {
        top[i] = edges[corner + 1 + i]
      }
    }
  }
  let base_inc = 1 + (if use_upsample { 1 } else { 0 })
  let mut xpos = dx
  for y in 0..<height {
    let frac = xpos & 0x3E
    let mut base = xpos >> 6
    let mut x = 0
    while x < width {
      if base < max_base_x {
        let v = top[base].to_int() * (64 - frac) + top[base + 1].to_int() * frac
        dst[y * stride + x] = ((v + 32) >> 6).to_byte()
      } else {
        while x < width {
          dst[y * stride + x] = top[max_base_x]
          x = x + 1
        }
        break
      }
      base = base + base_inc
      x = x + 1
    }
    xpos = xpos + dx
  }
}
