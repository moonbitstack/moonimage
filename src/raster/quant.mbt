// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Variance-guided median-cut color palette quantization & Floyd-Steinberg dithering.

///|
/// A quantized RGBA8 color palette with up to 256 entries.
pub(all) struct Palette {
  colors : Array[(Int32, Int32, Int32, Int32)]
}

///|
priv struct ColorBox {
  samples : Array[(Int32, Int32, Int32, Int32)]
  min_r : Int32
  max_r : Int32
  min_g : Int32
  max_g : Int32
  min_b : Int32
  max_b : Int32
}

///|
fn make_box(samples : Array[(Int32, Int32, Int32, Int32)]) -> ColorBox {
  let mut min_r = 255
  let mut max_r = 0
  let mut min_g = 255
  let mut max_g = 0
  let mut min_b = 255
  let mut max_b = 0
  for s in samples {
    if s.0 < min_r {
      min_r = s.0
    }
    if s.0 > max_r {
      max_r = s.0
    }
    if s.1 < min_g {
      min_g = s.1
    }
    if s.1 > max_g {
      max_g = s.1
    }
    if s.2 < min_b {
      min_b = s.2
    }
    if s.2 > max_b {
      max_b = s.2
    }
  }
  { samples, min_r, max_r, min_g, max_g, min_b, max_b, }
}

///|
fn box_score(b : ColorBox) -> Int32 {
  let dr = b.max_r - b.min_r
  let dg = b.max_g - b.min_g
  let db = b.max_b - b.min_b
  let span = if dr >= dg && dr >= db { dr } else if dg >= db { dg } else { db }
  span * b.samples.length()
}

///|
fn split_box(b : ColorBox) -> (ColorBox, ColorBox) {
  let dr = b.max_r - b.min_r
  let dg = b.max_g - b.min_g
  let db = b.max_b - b.min_b
  let axis = if dg >= dr && dg >= db { 1 } else if dr >= db { 0 } else { 2 }
  let sorted = b.samples.copy()
  sorted.sort_by(fn(p, q) {
    let vp = if axis == 0 { p.0 } else if axis == 1 { p.1 } else { p.2 }
    let vq = if axis == 0 { q.0 } else if axis == 1 { q.1 } else { q.2 }
    vp - vq
  })
  let mid = sorted.length() / 2
  let left : Array[(Int32, Int32, Int32, Int32)] = []
  let right : Array[(Int32, Int32, Int32, Int32)] = []
  for i in 0..<sorted.length() {
    if i < mid {
      left.push(sorted[i])
    } else {
      right.push(sorted[i])
    }
  }
  (make_box(left), make_box(right))
}

///|
fn box_average(b : ColorBox) -> (Int32, Int32, Int32, Int32) {
  let n = b.samples.length()
  if n == 0 {
    return (0, 0, 0, 255)
  }
  let mut sr = 0L
  let mut sg = 0L
  let mut sb = 0L
  let mut sa = 0L
  for s in b.samples {
    sr = sr + s.0.to_int64()
    sg = sg + s.1.to_int64()
    sb = sb + s.2.to_int64()
    sa = sa + s.3.to_int64()
  }
  let n64 = n.to_int64()
  (
    (sr / n64).to_int(),
    (sg / n64).to_int(),
    (sb / n64).to_int(),
    (sa / n64).to_int(),
  )
}

///|
/// Build a palette of at most `max_colors` entries from `image`.
pub fn Palette::from_image(image : Image, max_colors? : Int32) -> Palette {
  let target = max_colors.unwrap_or(256)
  let cap = if target < 1 { 1 } else if target > 256 { 256 } else { target }
  let samples : Array[(Int32, Int32, Int32, Int32)] = []
  let bpp = image.format.bytes()
  for y in 0..<image.height {
    for x in 0..<image.width {
      samples.push(
        read_pixel(image.pixels, y * image.stride + x * bpp, image.format).rgba8(),
      )
    }
  }
  if samples.is_empty() {
    return { colors: [(0, 0, 0, 255)], }
  }
  let boxes : Array[ColorBox] = [make_box(samples)]
  while boxes.length() < cap {
    let mut best_idx = -1
    let mut best_val = 0
    for i in 0..<boxes.length() {
      if boxes[i].samples.length() >= 2 {
        let s = box_score(boxes[i])
        if s > best_val {
          best_val = s
          best_idx = i
        }
      }
    }
    if best_idx < 0 {
      break
    }
    let chosen = boxes[best_idx]
    let (left, right) = split_box(chosen)
    boxes[best_idx] = left
    boxes.push(right)
  }
  let colors : Array[(Int32, Int32, Int32, Int32)] = []
  for b in boxes {
    colors.push(box_average(b))
  }
  { colors, }
}

///|
/// Find the nearest palette index using weighted perceptual squared distance.
pub fn Palette::nearest(
  self : Palette,
  r : Int32,
  g : Int32,
  b : Int32,
  a : Int32,
) -> Int32 {
  let mut best_i = 0
  let mut best_d = 2_147_483_647
  for i in 0..<self.colors.length() {
    let c = self.colors[i]
    let dr = r - c.0
    let dg = g - c.1
    let db = b - c.2
    let da = a - c.3
    let d = dr * dr * 2 + dg * dg * 4 + db * db * 3 + da * da * 4
    if d < best_d {
      best_d = d
      best_i = i
    }
  }
  best_i
}

///|
fn clamp_chan(v : Double) -> Int32 {
  if v <= 0.0 {
    0
  } else if v >= 255.0 {
    255
  } else {
    (v + 0.5).to_int()
  }
}

///|
/// Quantize `image` to `max_colors` with optional Floyd-Steinberg dithering.
/// Returns the quantized `Rgba8` image and its `Palette`.
pub fn Image::quantize(
  self : Image,
  max_colors? : Int32,
  dither? : Bool,
) -> (Image, Palette) {
  let palette = Palette::from_image(self, max_colors=max_colors.unwrap_or(256))
  let use_dither = dither.unwrap_or(true)
  let w = self.width
  let h = self.height
  let work : FixedArray[Double] = FixedArray::make(w * h * 4, 0.0)
  let bpp = self.format.bytes()
  for y in 0..<h {
    for x in 0..<w {
      let c = read_pixel(self.pixels, y * self.stride + x * bpp, self.format).rgba8()
      let at = (y * w + x) * 4
      work[at] = c.0.to_double()
      work[at + 1] = c.1.to_double()
      work[at + 2] = c.2.to_double()
      work[at + 3] = c.3.to_double()
    }
  }
  let out : FixedArray[Byte] = FixedArray::make(w * h * 4, b'\x00')
  for y in 0..<h {
    for x in 0..<w {
      let at = (y * w + x) * 4
      let r = clamp_chan(work[at])
      let g = clamp_chan(work[at + 1])
      let b = clamp_chan(work[at + 2])
      let a = clamp_chan(work[at + 3])
      let idx = palette.nearest(r, g, b, a)
      let c = palette.colors[idx]
      out[at] = c.0.to_byte()
      out[at + 1] = c.1.to_byte()
      out[at + 2] = c.2.to_byte()
      out[at + 3] = c.3.to_byte()
      if use_dither {
        let er = work[at] - c.0.to_double()
        let eg = work[at + 1] - c.1.to_double()
        let eb = work[at + 2] - c.2.to_double()
        if x + 1 < w {
          let i = (y * w + x + 1) * 4
          work[i] = work[i] + er * (7.0 / 16.0)
          work[i + 1] = work[i + 1] + eg * (7.0 / 16.0)
          work[i + 2] = work[i + 2] + eb * (7.0 / 16.0)
        }
        if y + 1 < h {
          if x > 0 {
            let i = ((y + 1) * w + x - 1) * 4
            work[i] = work[i] + er * (3.0 / 16.0)
            work[i + 1] = work[i + 1] + eg * (3.0 / 16.0)
            work[i + 2] = work[i + 2] + eb * (3.0 / 16.0)
          }
          let i = ((y + 1) * w + x) * 4
          work[i] = work[i] + er * (5.0 / 16.0)
          work[i + 1] = work[i + 1] + eg * (5.0 / 16.0)
          work[i + 2] = work[i + 2] + eb * (5.0 / 16.0)
          if x + 1 < w {
            let j = ((y + 1) * w + x + 1) * 4
            work[j] = work[j] + er * (1.0 / 16.0)
            work[j + 1] = work[j + 1] + eg * (1.0 / 16.0)
            work[j + 2] = work[j + 2] + eb * (1.0 / 16.0)
          }
        }
      }
    }
  }
  (assemble(w, h, Rgba8, out, self.premultiplied, self.metadata), palette)
}
