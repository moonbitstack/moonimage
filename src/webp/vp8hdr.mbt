// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
fn avg3(a : Int32, b : Int32, c : Int32) -> Int32 {
  (a + 2 * b + c + 2) >> 2
}

///|
fn avg2(a : Int32, b : Int32) -> Int32 {
  (a + b + 1) >> 1
}

///|
/// A four-by-four prediction into `out`, row after row, from the eight samples
/// above — `top[0..<4]` over the block and `top[4..<8]` past its right edge —
/// the four to its left, and the corner between them.
///
/// The ten modes are the specification's numbering: DC, true motion, vertical,
/// horizontal, down-right, vertical-right, down-left, vertical-left,
/// horizontal-down, horizontal-up.
fn predict4(
  mode : Int32,
  out : FixedArray[Int32],
  top : FixedArray[Int32],
  left : FixedArray[Int32],
  corner : Int32,
) -> Unit {
  // The samples are named as the specification names them: `corner` is X, the
  // row above is A B C D and past the edge E F G H, the column to the left is
  // I J K L. A destination is `out[x + 4 * y]`.
  if mode == 0 {
    let dc = (
        top[0] +
        top[1] +
        top[2] +
        top[3] +
        left[0] +
        left[1] +
        left[2] +
        left[3] +
        4
      ) >>
      3
    for i in 0..<16 {
      out[i] = dc
    }
  } else if mode == 1 {
    for y in 0..<4 {
      for x in 0..<4 {
        out[x + 4 * y] = clamp(left[y] + top[x] - corner, 0, 255)
      }
    }
  } else if mode == 2 {
    let row = [
      avg3(corner, top[0], top[1]),
      avg3(top[0], top[1], top[2]),
      avg3(top[1], top[2], top[3]),
      avg3(top[2], top[3], top[4]),
    ]
    for y in 0..<4 {
      for x in 0..<4 {
        out[x + 4 * y] = row[x]
      }
    }
  } else if mode == 3 {
    let first = avg3(corner, left[0], left[1])
    let second = avg3(left[0], left[1], left[2])
    let third = avg3(left[1], left[2], left[3])
    let fourth = avg3(left[2], left[3], left[3])
    for x in 0..<4 {
      out[x] = first
      out[x + 4] = second
      out[x + 8] = third
      out[x + 12] = fourth
    }
  } else if mode == 4 {
    // Down-right: a diagonal fan around the corner.
    out[12] = avg3(left[1], left[2], left[3])
    let third = avg3(left[0], left[1], left[2])
    out[13] = third
    out[8] = third
    let second = avg3(corner, left[0], left[1])
    out[14] = second
    out[9] = second
    out[4] = second
    let first = avg3(top[0], corner, left[0])
    out[15] = first
    out[10] = first
    out[5] = first
    out[0] = first
    let above = avg3(top[1], top[0], corner)
    out[11] = above
    out[6] = above
    out[1] = above
    let more = avg3(top[2], top[1], top[0])
    out[7] = more
    out[2] = more
    out[3] = avg3(top[3], top[2], top[1])
  } else if mode == 5 {
    // Vertical-right: the top row pushed down and right, the left column
    // pushed up and left.
    out[0] = avg2(corner, top[0])
    out[9] = out[0]
    out[1] = avg2(top[0], top[1])
    out[10] = out[1]
    out[2] = avg2(top[1], top[2])
    out[11] = out[2]
    out[3] = avg2(top[2], top[3])
    out[12] = avg3(left[2], left[1], left[0])
    out[8] = avg3(left[1], left[0], corner)
    out[4] = avg3(left[0], corner, top[0])
    out[13] = out[4]
    out[5] = avg3(corner, top[0], top[1])
    out[14] = out[5]
    out[6] = avg3(top[0], top[1], top[2])
    out[15] = out[6]
    out[7] = avg3(top[1], top[2], top[3])
  } else if mode == 6 {
    // Down-left: everything comes from the row above, sliding right.
    out[0] = avg3(top[0], top[1], top[2])
    out[4] = avg3(top[1], top[2], top[3])
    out[1] = out[4]
    out[8] = avg3(top[2], top[3], top[4])
    out[5] = out[8]
    out[2] = out[8]
    out[12] = avg3(top[3], top[4], top[5])
    out[9] = out[12]
    out[6] = out[12]
    out[3] = out[12]
    out[13] = avg3(top[4], top[5], top[6])
    out[10] = out[13]
    out[7] = out[13]
    out[14] = avg3(top[5], top[6], top[7])
    out[11] = out[14]
    out[15] = avg3(top[6], top[7], top[7])
  } else if mode == 7 {
    // Vertical-left: the same fan as down-left at half the slope.
    out[0] = avg2(top[0], top[1])
    out[8] = avg2(top[1], top[2])
    out[1] = out[8]
    out[9] = avg2(top[2], top[3])
    out[2] = out[9]
    out[10] = avg2(top[3], top[4])
    out[3] = out[10]
    out[4] = avg3(top[0], top[1], top[2])
    out[12] = avg3(top[1], top[2], top[3])
    out[5] = out[12]
    out[13] = avg3(top[2], top[3], top[4])
    out[6] = out[13]
    out[14] = avg3(top[3], top[4], top[5])
    out[7] = out[14]
    out[11] = avg3(top[4], top[5], top[6])
    out[15] = avg3(top[5], top[6], top[7])
  } else if mode == 8 {
    // Horizontal-down: the left column pushed down and right.
    out[0] = avg2(left[0], corner)
    out[6] = out[0]
    out[4] = avg2(left[1], left[0])
    out[10] = out[4]
    out[8] = avg2(left[2], left[1])
    out[14] = out[8]
    out[12] = avg2(left[3], left[2])
    out[3] = avg3(top[0], top[1], top[2])
    out[2] = avg3(corner, top[0], top[1])
    out[1] = avg3(left[0], corner, top[0])
    out[7] = out[1]
    out[5] = avg3(left[1], left[0], corner)
    out[11] = out[5]
    out[9] = avg3(left[2], left[1], left[0])
    out[15] = out[9]
    out[13] = avg3(left[3], left[2], left[1])
  } else {
    // Horizontal-up: the left column slid down, the last sample repeated across
    // the bottom right.
    out[0] = avg2(left[0], left[1])
    out[2] = avg2(left[1], left[2])
    out[4] = out[2]
    out[6] = avg2(left[2], left[3])
    out[8] = out[6]
    out[1] = avg3(left[0], left[1], left[2])
    out[3] = avg3(left[1], left[2], left[3])
    out[5] = out[3]
    out[7] = avg3(left[2], left[3], left[3])
    out[9] = out[7]
    out[10] = left[3]
    out[11] = left[3]
    out[12] = left[3]
    out[13] = left[3]
    out[14] = left[3]
    out[15] = left[3]
  }
}

///|
/// Which of the seven sixteen-by-sixteen or chroma predictors a mode means: the
/// DC one degrades when it has no row above or no column to the left, and which
/// it lacks is a property of the macroblock, not of the block.
fn corner_mode(mb_x : Int32, mb_y : Int32, mode : Int32) -> Int32 {
  if mode != 0 {
    mode
  } else if mb_x == 0 {
    if mb_y == 0 {
      6
    } else {
      5
    }
  } else if mb_y == 0 {
    4
  } else {
    0
  }
}

///|
/// A sixteen-by-sixteen prediction, written straight into the plane.
fn predict16(
  mode : Int32,
  plane : FixedArray[Int32],
  base : Int32,
  stride : Int32,
) -> Unit {
  if mode == 4 {
    // No row above: the DC comes from the column to the left alone.
    let mut dc = 8
    for j in 0..<16 {
      dc = dc + plane[base - 1 + j * stride]
    }
    let value = dc >> 4
    for y in 0..<16 {
      for x in 0..<16 {
        plane[base + y * stride + x] = value
      }
    }
  } else if mode == 5 {
    // No column to the left: the DC comes from the row above alone.
    let mut dc = 8
    for j in 0..<16 {
      dc = dc + plane[base - stride + j]
    }
    let value = dc >> 4
    for y in 0..<16 {
      for x in 0..<16 {
        plane[base + y * stride + x] = value
      }
    }
  } else if mode == 6 {
    for y in 0..<16 {
      for x in 0..<16 {
        plane[base + y * stride + x] = 128
      }
    }
  } else if mode == 0 {
    let mut dc = 16
    for j in 0..<16 {
      dc = dc + plane[base - 1 + j * stride] + plane[base - stride + j]
    }
    let value = dc >> 5
    for y in 0..<16 {
      for x in 0..<16 {
        plane[base + y * stride + x] = value
      }
    }
  } else if mode == 1 {
    for y in 0..<16 {
      let left = plane[base - 1 + y * stride]
      for x in 0..<16 {
        plane[base + y * stride + x] = clamp(
          left + plane[base - stride + x] - plane[base - stride - 1],
          0,
          255,
        )
      }
    }
  } else if mode == 2 {
    for y in 0..<16 {
      for x in 0..<16 {
        plane[base + y * stride + x] = plane[base - stride + x]
      }
    }
  } else {
    for y in 0..<16 {
      let left = plane[base - 1 + y * stride]
      for x in 0..<16 {
        plane[base + y * stride + x] = left
      }
    }
  }
}
