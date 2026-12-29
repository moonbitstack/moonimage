// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Every macroblock, in the order the reader takes them: the modes into the
/// header's partition and the coefficients into the token partition.
fn encode_macroblocks(
  image : @raster.Image,
  frame : Frame,
  header : BoolWriter,
  tokens : BoolWriter,
) -> Unit {
  let mb_w = frame.mb_w
  let mb_h = frame.mb_h
  let sy = mb_w * 16 + 16
  let sc = mb_w * 8 + 16
  let py = FixedArray::make((mb_h * 16 + 2) * sy, 0)
  let pu = FixedArray::make((mb_h * 8 + 2) * sc, 0)
  let pv = FixedArray::make((mb_h * 8 + 2) * sc, 0)
  fill_border(py, sy, mb_w * 16, mb_h * 16)
  fill_border(pu, sc, mb_w * 8, mb_h * 8)
  fill_border(pv, sc, mb_w * 8, mb_h * 8)
  let planes : Planes = { y: py, u: pu, v: pv, sy, sc, }
  let (source_y, source_u, source_v) = source_planes(image, mb_w, mb_h)
  let modes = FixedArray::make(20, 0)
  let coeffs = FixedArray::make(384, 0)
  let nz_top = FixedArray::make(mb_w, 0)
  let nz_dc_top = FixedArray::make(mb_w, 0)
  let nz_left = FixedArray::make(2, 0)
  for mb_y in 0..<mb_h {
    for i in 0..<2 {
      nz_left[i] = 0
    }
    for mb_x in 0..<mb_w {
      let px = mb_x * 16
      let py_at = mb_y * 16
      let base = at(sy, px, py_at)
      let luma_mode = choose_16(
        source_y,
        mb_w * 16,
        planes.y,
        base,
        sy,
        mb_x,
        mb_y,
      )
      predict16(corner_mode(mb_x, mb_y, luma_mode), planes.y, base, sy)
      let chroma_mode = choose_8(
        source_u,
        mb_w * 8,
        planes.u,
        at(sc, mb_x * 8, mb_y * 8),
        sc,
        mb_x,
        mb_y,
      )
      write_modes(header, luma_mode, chroma_mode)
      modes[16] = luma_mode
      modes[17] = chroma_mode
      encode_residual(
        frame, planes, source_y, source_u, source_v, coeffs, modes, tokens, nz_top,
        nz_dc_top, nz_left, mb_x, mb_y,
      )
    }
  }
}

///|
/// The modes of one macroblock, which is the whole-block form: no subblock modes
/// at all, because a sixteen-by-sixteen prediction costs four bits and the
/// subblock forms cost more to send than they win back on a photograph.
fn write_modes(header : BoolWriter, luma : Int32, chroma : Int32) -> Unit {
  header.put(1, 145) // a sixteen-by-sixteen block
  if luma == 1 {
    header.put(1, 156)
    header.put(1, 128)
  } else if luma == 3 {
    header.put(1, 156)
    header.put(0, 128)
  } else if luma == 2 {
    header.put(0, 156)
    header.put(1, 163)
  } else {
    header.put(0, 156)
    header.put(0, 163)
  }
  if chroma == 0 {
    header.put(0, 142)
  } else if chroma == 2 {
    header.put(1, 142)
    header.put(0, 114)
  } else if chroma == 1 {
    header.put(1, 142)
    header.put(1, 114)
    header.put(1, 183)
  } else {
    header.put(1, 142)
    header.put(1, 114)
    header.put(0, 183)
  }
}

///|
/// The picture as three planes of samples, padded out to whole macroblocks by
/// repeating the last row and column: a partial macroblock predicts from what is
/// there, and what is there is the edge.
fn source_planes(
  image : @raster.Image,
  mb_w : Int32,
  mb_h : Int32,
) -> (FixedArray[Int32], FixedArray[Int32], FixedArray[Int32]) {
  let rgba = image.convert(@raster.PixelFormat::Rgba8)
  let width = image.width
  let height = image.height
  let wide = mb_w * 16
  let tall = mb_h * 16
  let y : FixedArray[Int32] = FixedArray::make(wide * tall, 0)
  let u : FixedArray[Int32] = FixedArray::make(mb_w * 8 * (mb_h * 8), 0)
  let v : FixedArray[Int32] = FixedArray::make(mb_w * 8 * (mb_h * 8), 0)
  for row in 0..<tall {
    let sy = if row >= height { height - 1 } else { row }
    for column in 0..<wide {
      let sx = if column >= width { width - 1 } else { column }
      let at = (sy * width + sx) * 4
      let r = rgba.pixels[at].to_int()
      let g = rgba.pixels[at + 1].to_int()
      let b = rgba.pixels[at + 2].to_int()
      y[row * wide + column] = ((66 * r + 129 * g + 25 * b + 128) >> 8) + 16
    }
  }
  let cw = mb_w * 8
  let ch = mb_h * 8
  for row in 0..<ch {
    for column in 0..<cw {
      // The chroma of a pixel is the average of the two by two it stands for.
      let mut r = 0
      let mut g = 0
      let mut b = 0
      for dy in 0..<2 {
        for dx in 0..<2 {
          let mut sy = row * 2 + dy
          let mut sx = column * 2 + dx
          if sy >= height {
            sy = height - 1
          }
          if sx >= width {
            sx = width - 1
          }
          let at = (sy * width + sx) * 4
          r = r + rgba.pixels[at].to_int()
          g = g + rgba.pixels[at + 1].to_int()
          b = b + rgba.pixels[at + 2].to_int()
        }
      }
      r = (r + 2) >> 2
      g = (g + 2) >> 2
      b = (b + 2) >> 2
      u[row * cw + column] = ((-38 * r - 74 * g + 112 * b + 128) >> 8) + 128
      v[row * cw + column] = ((112 * r - 94 * g - 18 * b + 128) >> 8) + 128
    }
  }
  (y, u, v)
}

///|
/// Which of the four sixteen-by-sixteen predictions is closest to the picture,
/// by the sum of the differences rather than their squares: what the eye finds
/// wrong at a block edge is the step, and a step is a difference.
fn choose_16(
  source : FixedArray[Int32],
  wide : Int32,
  plane : FixedArray[Int32],
  base : Int32,
  stride : Int32,
  mb_x : Int32,
  mb_y : Int32,
) -> Int32 {
  let mut best = 0
  let mut closest = -1
  for mode in 0..<4 {
    predict16(corner_mode(mb_x, mb_y, mode), plane, base, stride)
    let mut total = 0
    for row in 0..<16 {
      for column in 0..<16 {
        total = total +
          (source[(mb_y * 16 + row) * wide + mb_x * 16 + column] -
          plane[base + row * stride + column]).abs()
      }
    }
    if closest < 0 || total < closest {
      closest = total
      best = mode
    }
  }
  best
}

///|
fn choose_8(
  source : FixedArray[Int32],
  wide : Int32,
  plane : FixedArray[Int32],
  base : Int32,
  stride : Int32,
  mb_x : Int32,
  mb_y : Int32,
) -> Int32 {
  let mut best = 0
  let mut closest = -1
  for mode in 0..<4 {
    predict8(corner_mode(mb_x, mb_y, mode), plane, base, stride)
    let mut total = 0
    for row in 0..<8 {
      for column in 0..<8 {
        total = total +
          (source[(mb_y * 8 + row) * wide + mb_x * 8 + column] -
          plane[base + row * stride + column]).abs()
      }
    }
    if closest < 0 || total < closest {
      closest = total
      best = mode
    }
  }
  best
}

// ---------------------------------------------------------------------------
// Coefficients

///|
/// A magnitude above one, in the four lengths the format gives them: two to
/// four, five to six, seven to ten, and then a category whose width says how
/// many more bits there are.
fn write_large(
  tokens : BoolWriter,
  probs : FixedArray[Int32],
  base : Int32,
  value : Int32,
) -> Unit {
  if value <= 4 {
    tokens.put(0, probs[base + 3])
    if value == 2 {
      tokens.put(0, probs[base + 4])
    } else {
      tokens.put(1, probs[base + 4])
      tokens.put(value - 3, probs[base + 5])
    }
  } else if value <= 6 {
    tokens.put(1, probs[base + 3])
    tokens.put(0, probs[base + 6])
    tokens.put(0, probs[base + 7])
    tokens.put(value - 5, 159)
  } else if value <= 10 {
    tokens.put(1, probs[base + 3])
    tokens.put(0, probs[base + 6])
    tokens.put(1, probs[base + 7])
    let offset = value - 7
    tokens.put(offset >> 1, 165)
    tokens.put(offset & 1, 145)
  } else {
    tokens.put(1, probs[base + 3])
    tokens.put(1, probs[base + 6])
    let category = if value <= 18 {
      0
    } else if value <= 34 {
      1
    } else if value <= 66 {
      2
    } else {
      3
    }
    let high = category >> 1
    tokens.put(high, probs[base + 8])
    tokens.put(category & 1, probs[base + 9 + high])
    let table = if category == 0 {
      cat3
    } else if category == 1 {
      cat4
    } else if category == 2 {
      cat5
    } else {
      cat6
    }
    let mut magnitude = value - 3 - (8 << category)
    let bits = table.length()
    for i in 0..<bits {
      let bit = (magnitude >> (bits - 1 - i)) & 1
      tokens.put(bit, table[i])
    }
    magnitude = 0
    let _ = magnitude
  }
}

///|
/// One block of levels in the scan order, from `first` on, and the position the
/// reader will stop at.
fn write_coefficients(
  tokens : BoolWriter,
  frame : Frame,
  kind : Int32,
  context : Int32,
  levels : FixedArray[Int32],
  offset : Int32,
  first : Int32,
) -> Int32 {
  let mut last = -1
  for n in first..<16 {
    if levels[offset + zigzag[n]] != 0 {
      last = n
    }
  }
  let mut n = first
  let mut base = probability_base(kind, bands[n], context)
  while n < 16 {
    if n > last {
      tokens.put(0, frame.probs[base])
      return n
    }
    tokens.put(1, frame.probs[base])
    // The run of zeroes before the next coefficient: a nought for each, and a
    // one on the coefficient itself, which is why a non-zero one still costs a
    // bit here.
    while n <= last && levels[offset + zigzag[n]] == 0 {
      tokens.put(0, frame.probs[base + 1])
      n = n + 1
      if n == 16 {
        return 16
      }
      base = probability_base(kind, bands[n], 0)
    }
    tokens.put(1, frame.probs[base + 1])
    let value = levels[offset + zigzag[n]]
    let magnitude = value.abs()
    let next = probability_base(kind, bands[n + 1], 0)
    if magnitude == 1 {
      tokens.put(0, frame.probs[base + 2])
      base = next + 11
    } else {
      tokens.put(1, frame.probs[base + 2])
      write_large(tokens, frame.probs, base, magnitude)
      base = next + 22
    }
    tokens.put(if value < 0 { 1 } else { 0 }, 128)
    n = n + 1
  }
  n
}
