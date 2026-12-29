// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// The second quarter: both edges, the one above for the samples that reach
/// past the corner and the one to the left for the rest.
fn predict_z2(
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
  let mut dy = dr_derivative[(angle - 90) >> 1]
  let mut dx = dr_derivative[(180 - angle) >> 1]
  let upsample_left = may_filter && upsample(width + height, 180 - angle, is_sm)
  let upsample_above = may_filter && upsample(width + height, angle - 90, is_sm)
  // The corner sits at 64 in the working edge so that the column to the left,
  // which the walk reads backwards, has room, and the row above has room past
  // the corner for the sample the interpolation reads one step beyond the block.
  let edge : FixedArray[Byte] = FixedArray::make(144, b'\x00')
  let at = 72
  if upsample_above {
    upsample_edge(edge, at, width + 1, edges, corner, 0, width + 1)
    dx = dx << 1
  } else {
    let strength = if may_filter {
      filter_strength(width + height, angle - 90, is_sm)
    } else {
      0
    }
    if strength != 0 {
      filter_edge(
        edge,
        at + 1,
        width,
        0,
        width,
        edges,
        corner + 1,
        -1,
        width,
        strength,
      )
    } else {
      for i in 0..<width {
        edge[at + 1 + i] = edges[corner + 1 + i]
      }
    }
  }
  if upsample_left {
    upsample_edge(
      edge,
      at - height * 2,
      height + 1,
      edges,
      corner - height,
      0,
      height + 1,
    )
    dy = dy << 1
  } else {
    let strength = if may_filter {
      filter_strength(width + height, 180 - angle, is_sm)
    } else {
      0
    }
    if strength != 0 {
      filter_edge(
        edge,
        at - height,
        height,
        0,
        height,
        edges,
        corner - height,
        0,
        height + 1,
        strength,
      )
    } else {
      for i in 0..<height {
        edge[at - height + i] = edges[corner - height + i]
      }
    }
  }
  edge[at] = edges[corner]
  let base_inc_x = 1 + (if upsample_above { 1 } else { 0 })
  let left_step = 1 + (if upsample_left { 1 } else { 0 })
  let left = at - left_step
  let mut ypos_row = ((1 + (if upsample_above { 1 } else { 0 })) << 6) - dx
  for y in 0..<height {
    let mut base_x = ypos_row >> 6
    let frac_x = ypos_row & 0x3E
    let mut ypos = (y << (6 + (if upsample_left { 1 } else { 0 }))) - dy
    for x in 0..<width {
      let v = if base_x >= 0 {
        edge[at + base_x].to_int() * (64 - frac_x) +
        edge[at + base_x + 1].to_int() * frac_x
      } else {
        let base_y = ypos >> 6
        let frac_y = ypos & 0x3E
        edge[left - base_y].to_int() * (64 - frac_y) +
        edge[left - (base_y + 1)].to_int() * frac_y
      }
      dst[y * stride + x] = ((v + 32) >> 6).to_byte()
      base_x = base_x + base_inc_x
      ypos = ypos - dy
    }
    ypos_row = ypos_row - dx
  }
}

///|
/// The third quarter: everything is read from the column to the left, walking
/// down as the block is walked across.
fn predict_z3(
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
  let mut dy = dr_derivative[(270 - angle) >> 1]
  // The left edge is kept the way it is read: index nought is the sample beside
  // the corner and the walk counts away from it.
  let left : FixedArray[Byte] = FixedArray::make(128, b'\x00')
  let work : FixedArray[Byte] = FixedArray::make(128, b'\x00')
  let mut max_base_y = height + imin(width, height) - 1
  let use_upsample = may_filter && upsample(width + height, angle - 180, is_sm)
  if use_upsample {
    upsample_edge(
      work,
      0,
      width + height,
      edges,
      corner - (width + height),
      imax(width - height, 0),
      width + height + 1,
    )
    max_base_y = 2 * (width + height) - 2
    for i in 0..<(max_base_y + 1) {
      left[i] = work[max_base_y - i]
    }
    dy = dy << 1
  } else {
    let strength = if may_filter {
      filter_strength(width + height, angle - 180, is_sm)
    } else {
      0
    }
    if strength != 0 {
      filter_edge(
        work,
        0,
        width + height,
        0,
        width + height,
        edges,
        corner - (width + height),
        imax(width - height, 0),
        width + height + 1,
        strength,
      )
      max_base_y = width + height - 1
      for i in 0..<(max_base_y + 1) {
        left[i] = work[max_base_y - i]
      }
    } else {
      for i in 0..<(max_base_y + 1) {
        left[i] = edges[corner - 1 - i]
      }
    }
  }
  let base_inc = 1 + (if use_upsample { 1 } else { 0 })
  let mut ypos = dy
  for x in 0..<width {
    let frac = ypos & 0x3E
    let mut base = ypos >> 6
    let mut y = 0
    while y < height {
      if base < max_base_y {
        let v = left[base].to_int() * (64 - frac) +
          left[base + 1].to_int() * frac
        dst[y * stride + x] = ((v + 32) >> 6).to_byte()
      } else {
        while y < height {
          dst[y * stride + x] = left[max_base_y]
          y = y + 1
        }
        break
      }
      base = base + base_inc
      y = y + 1
    }
    ypos = ypos + dy
  }
}
