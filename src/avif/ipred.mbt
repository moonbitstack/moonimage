// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Intra prediction: the block a neighbour's edges predict, and the arithmetic
// each of the thirteen modes does with them.
//
// The edges follow the reference's layout, which is worth stating because it is
// not the obvious one: `corner` is the sample diagonally above-left, `top(i)` is
// the i-th sample of the row above counting from nought, and `left(i)` is the
// i-th sample of the column to the left. A caller hands in one buffer and the
// index of the corner; the row above runs forward from it, the column to the
// left runs backwards, and both are `width`/`height` long.
//
// The directional modes are the interesting ones. An angle says how far along
// the edge one step across the block travels, through a table of derivatives;
// whether the edge is filtered first, and how strongly, depends on the size of
// the block and how far the angle is from vertical or horizontal, and for the
// shallowest angles the edge is upsampled to twice its length before the walk
// starts. All three of those choices are in the reference's tables rather than
// in this file, because they are the format's decisions rather than ours.

///|
/// The predictors a block can be told to use beyond the thirteen modes: the
/// three the reference derives from them when an edge is missing, and the
/// filter that predicts from the block above it.
///
/// They are numbered past the thirteen rather than at the three the reference
/// gives them, because the three the reference gives them are the numbers of
/// directional modes, and a predictor that took mode three to mean "left of the
/// edge only" could no longer be handed a diagonal. Nothing outside this package
/// sees the numbers.
let filter_pred : Int32 = 13

///|
let dc_128_pred : Int32 = 14

///|
let top_dc_pred : Int32 = 15

///|
let left_dc_pred : Int32 = 16

///|
/// Which predictor a mode names, as the format numbers them.
let dc_pred : Int32 = 0

///|
let vert_pred : Int32 = 1

///|
let hor_pred : Int32 = 2

///|
let smooth_pred : Int32 = 9

///|
let smooth_v_pred : Int32 = 10

///|
let smooth_h_pred : Int32 = 11

///|
let paeth_pred : Int32 = 12

///|
fn imin(a : Int32, b : Int32) -> Int32 {
  if a < b {
    a
  } else {
    b
  }
}

///|
fn imax(a : Int32, b : Int32) -> Int32 {
  if a > b {
    a
  } else {
    b
  }
}

///|
fn iclip(value : Int32, low : Int32, high : Int32) -> Int32 {
  if value < low {
    low
  } else if value > high {
    high
  } else {
    value
  }
}

///|
/// The average of the row above and the column to the left, rounded as the
/// format rounds it: the sum of both edges, halved, and for a block that is not
/// square scaled by three quarters or a half depending on how far from square
/// it is.
fn dc_value(
  edges : FixedArray[Byte],
  corner : Int32,
  width : Int32,
  height : Int32,
) -> Int32 {
  let mut dc = (width + height) >> 1
  for i in 0..<width {
    dc = dc + edges[corner + 1 + i].to_int()
  }
  for i in 0..<height {
    dc = dc + edges[corner - 1 - i].to_int()
  }
  dc = dc >> (width + height).ctz()
  if width != height {
    dc = if width > height * 2 || height > width * 2 {
      (dc * 0x3334) >> 16
    } else {
      (dc * 0x5556) >> 16
    }
  }
  dc
}

///|
fn splat(
  dst : FixedArray[Byte],
  stride : Int32,
  width : Int32,
  height : Int32,
  value : Int32,
) -> Unit {
  let byte = value.to_byte()
  for y in 0..<height {
    for x in 0..<width {
      dst[y * stride + x] = byte
    }
  }
}

///|
/// How strongly the edge is filtered before a directional walk, if at all.
fn filter_strength(side : Int32, angle : Int32, is_sm : Bool) -> Int32 {
  if is_sm {
    if side <= 8 {
      if angle >= 64 {
        return 2
      }
      if angle >= 40 {
        return 1
      }
    } else if side <= 16 {
      if angle >= 48 {
        return 2
      }
      if angle >= 20 {
        return 1
      }
    } else if side <= 24 {
      if angle >= 4 {
        return 3
      }
    } else {
      return 3
    }
  } else if side <= 8 {
    if angle >= 56 {
      return 1
    }
  } else if side <= 16 {
    if angle >= 40 {
      return 1
    }
  } else if side <= 24 {
    if angle >= 32 {
      return 3
    }
    if angle >= 16 {
      return 2
    }
    if angle >= 8 {
      return 1
    }
  } else if side <= 32 {
    if angle >= 32 {
      return 3
    }
    if angle >= 4 {
      return 2
    }
    return 1
  } else {
    return 3
  }
  0
}

///|
/// The three kernels a filtered edge is convolved with, one per strength.
let edge_kernels : FixedArray[FixedArray[Int32]] = [
  [0, 4, 8, 4, 0],
  [0, 5, 6, 5, 0],
  [2, 4, 4, 4, 2],
]

///|
/// One edge, filtered: the samples within `from..to` are convolved with the
/// kernel of the strength, and the ends are taken as they are.
fn filter_edge(
  out : FixedArray[Byte],
  out_at : Int32,
  size : Int32,
  limit_from : Int32,
  limit_to : Int32,
  source : FixedArray[Byte],
  source_at : Int32,
  from : Int32,
  to : Int32,
  strength : Int32,
) -> Unit {
  let kernel = edge_kernels[strength - 1]
  let mut i = 0
  while i < imin(size, limit_from) {
    out[out_at + i] = source[source_at + iclip(i, from, to - 1)]
    i = i + 1
  }
  while i < imin(limit_to, size) {
    let mut total = 0
    for j in 0..<5 {
      total = total +
        source[source_at + iclip(i - 2 + j, from, to - 1)].to_int() * kernel[j]
    }
    out[out_at + i] = ((total + 8) >> 4).to_byte()
    i = i + 1
  }
  while i < size {
    out[out_at + i] = source[source_at + iclip(i, from, to - 1)]
    i = i + 1
  }
}

///|
/// Whether an edge is doubled before the walk: only the shallowest angles on the
/// smallest blocks, where a step along the edge is less than one sample.
fn upsample(wh : Int32, angle : Int32, is_sm : Bool) -> Bool {
  angle < 40 && wh <= (if is_sm { 8 } else { 16 })
}

///|
/// An edge doubled, each new sample the four-tap interpolation of its
/// neighbours that the format specifies.
fn upsample_edge(
  out : FixedArray[Byte],
  out_at : Int32,
  hsz : Int32,
  source : FixedArray[Byte],
  source_at : Int32,
  from : Int32,
  to : Int32,
) -> Unit {
  let kernel : FixedArray[Int32] = [-1, 9, 9, -1]
  let mut i = 0
  while i < hsz - 1 {
    out[out_at + i * 2] = source[source_at + iclip(i, from, to - 1)]
    let mut total = 0
    for j in 0..<4 {
      total = total +
        source[source_at + iclip(i + j - 1, from, to - 1)].to_int() * kernel[j]
    }
    out[out_at + i * 2 + 1] = clip_pixel((total + 8) >> 4).to_byte()
    i = i + 1
  }
  out[out_at + i * 2] = source[source_at + iclip(i, from, to - 1)]
}
