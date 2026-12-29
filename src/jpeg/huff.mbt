// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// One refinement bit on a coefficient that already has a value.
fn refine_bit(
  reader : BitsReader,
  component : Component,
  index : Int32,
  delta : Int32,
) -> Unit {
  if reader.bit() == 0 {
    return
  }
  let value = component.coeffs[index]
  // The bit is only added once per pass, so a coefficient that already has it
  // does not get it twice.
  if (value & delta) != 0 {
    return
  }
  if value > 0 {
    component.coeffs[index] = value + delta
  } else {
    component.coeffs[index] = value - delta
  }
}

///|
/// The zig-zag order coefficients come in.
let zigzag_order : Array[Int32] = [
  0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, 48,
  41, 34, 27, 20, 13, 6, 7, 14, 21, 28, 35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15,
  23, 30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62,
  63,
]

///|
fn zigzag(k : Int32) -> Int32 {
  zigzag_order[k]
}

///|
/// The value a JPEG writes for a magnitude in `bits` bits.
fn decode_symbol(
  reader : BitsReader,
  table : Huffman,
) -> Int32 raise @raster.Refused {
  let mut code = 0
  let mut first = 0
  let mut index = 0
  for length in 1..<=16 {
    code = (code << 1) | reader.bit()
    let count = table.counts[length - 1]
    if code - first < count {
      return table.symbols[index + code - first]
    }
    index = index + count
    first = (first + count) << 1
  }
  raise @raster.Unexpected(
    at=reader.position,
    got="a code no table has",
    want="a shorter code",
  )
}

///|
/// Bits, read the way JPEG writes them: most significant first, with a zero byte
/// after every 0xFF so that the stream cannot look like a marker.
priv struct BitsReader {
  data : BytesView
  mut position : Int32
  mut bits : Int32
  mut count : Int32
}

///|
fn BitsReader::new(data : BytesView, position : Int32) -> BitsReader {
  { data, position, bits: 0, count: 0, }
}

///|
fn BitsReader::fill(self : BitsReader) -> Unit {
  while self.count == 0 {
    if self.position >= self.data.length() {
      self.bits = 0
      self.count = 8
      return
    }
    let byte = self.data[self.position].to_int()
    if byte == 0xFF && self.position + 1 < self.data.length() {
      if self.data[self.position + 1].to_int() == 0x00 {
        self.position = self.position + 2
      } else {
        // A marker, so the scan has ended: feed zeroes rather than run away.
        self.bits = 0
        self.count = 8
        return
      }
    } else {
      self.position = self.position + 1
    }
    self.bits = byte
    self.count = 8
  }
}

///|
fn BitsReader::bit(self : BitsReader) -> Int32 {
  self.fill()
  self.count = self.count - 1
  (self.bits >> self.count) & 1
}

///|
fn BitsReader::bits(self : BitsReader, count : Int32) -> Int32 {
  let mut value = 0
  for _ in 0..<count {
    value = (value << 1) | self.bit()
  }
  value
}

///|
/// Skip to the next restart marker, and reset the bit stream on it.
fn BitsReader::restart(self : BitsReader) -> Unit {
  self.bits = 0
  self.count = 0
  while self.position + 1 < self.data.length() {
    if self.data[self.position].to_int() == 0xFF {
      let marker = self.data[self.position + 1].to_int()
      if marker >= 0xD0 && marker <= 0xD7 {
        self.position = self.position + 2
        return
      }
      if marker != 0x00 {
        return
      }
    }
    self.position = self.position + 1
  }
}

///|
/// Dequantise, transform, upsample and colour-convert into pixels.
fn assemble(
  components : Array[Component],
  width : Int32,
  height : Int32,
  hmax : Int32,
  vmax : Int32,
  quants : Array[Quant?],
) -> @raster.Image raise @raster.Refused {
  let count = components.length()
  let planes : Array[FixedArray[Byte]] = []
  for index in 0..<count {
    let component = components[index]
    let table = match quants[component.quant & 3] {
      Some(table) => table
      None =>
        raise @raster.Unexpected(
          at=0,
          got="no quantisation table",
          want="one the frame names",
        )
    }
    let plane_width = component.blocks_w * 8
    let plane : FixedArray[Byte] = FixedArray::make(
      plane_width * component.blocks_h * 8,
      b'\x00',
    )
    let block : FixedArray[Double] = FixedArray::make(64, 0.0)
    for by in 0..<component.blocks_h {
      for bx in 0..<component.blocks_w {
        let at = (by * component.blocks_w + bx) * 64
        for k in 0..<64 {
          block[k] = (component.coeffs[at + k] * table.values[k]).to_double()
        }
        inverse_dct(block)
        for y in 0..<8 {
          for x in 0..<8 {
            plane[(by * 8 + y) * plane_width + bx * 8 + x] = clamp_byte(
              block[y * 8 + x] + 128.0,
            )
          }
        }
      }
    }
    planes.push(
      upsample(
        plane,
        plane_width,
        component.blocks_h * 8,
        width,
        height,
        hmax / component.h,
        vmax / component.v,
      ),
    )
  }
  let out_format = if count == 1 {
    @raster.PixelFormat::Gray8
  } else {
    @raster.PixelFormat::Rgb8
  }
  let stride = width * out_format.bytes()
  let output : FixedArray[Byte] = FixedArray::make(stride * height, b'\x00')
  for y in 0..<height {
    for x in 0..<width {
      let at = y * stride + x * out_format.bytes()
      if count == 1 {
        output[at] = planes[0][y * width + x]
      } else if count >= 3 {
        let luma = planes[0][y * width + x].to_int()
        let cb = planes[1][y * width + x].to_int()
        let cr = planes[2][y * width + x].to_int()
        let (red, green, blue) = ycbcr_to_rgb(luma, cb, cr)
        output[at] = red.to_byte()
        output[at + 1] = green.to_byte()
        output[at + 2] = blue.to_byte()
      }
    }
  }
  {
    width,
    height,
    format: out_format,
    stride,
    pixels: Bytes::from_array(output.clamped_view()),
    premultiplied: false,
    metadata: @raster.Metadata::default(),
  }
}

///|
/// Scale a component's plane up to the size of the image.
///
/// The triangle filter the reference decoder uses: a sample is worth three
/// quarters and its neighbour one, which keeps a colour edge from turning into a
/// staircase of blocks. With both axes doubled the two dimensions are worked out
/// together and rounded once, because two passes round twice and the last sample
/// of every row and column comes out a step away from the reference.
fn upsample(
  plane : FixedArray[Byte],
  plane_width : Int32,
  plane_height : Int32,
  width : Int32,
  height : Int32,
  hx : Int32,
  vy : Int32,
) -> FixedArray[Byte] {
  if hx == 2 && vy == 2 {
    let out : FixedArray[Byte] = FixedArray::make(width * height, b'\x00')
    for y in 0..<height {
      let near_row = clamp_index(y / 2, plane_height)
      let far_row = if y % 2 == 0 {
        clamp_index(y / 2 - 1, plane_height)
      } else {
        clamp_index(y / 2 + 1, plane_height)
      }
      for x in 0..<width {
        let near_column = x / 2
        let far_column = if x % 2 == 0 {
          clamp_index(near_column - 1, plane_width)
        } else {
          clamp_index(near_column + 1, plane_width)
        }
        let here = plane[near_row * plane_width + near_column].to_int() * 3 +
          plane[far_row * plane_width + near_column].to_int()
        let there = plane[near_row * plane_width + far_column].to_int() * 3 +
          plane[far_row * plane_width + far_column].to_int()
        let bias = if x % 2 == 0 { 8 } else { 7 }
        out[y * width + x] = ((here * 3 + there + bias) >> 4).to_byte()
      }
    }
    return out
  }
  let wide : FixedArray[Byte] = FixedArray::make(width * plane_height, b'\x00')
  for y in 0..<plane_height {
    for x in 0..<width {
      if hx != 2 {
        // A factor other than two has no filter of the reference decoder's to
        // imitate, so the sample the position falls in is the sample it gets.
        wide[y * width + x] = plane[y * plane_width +
          clamp_index(x / hx, plane_width)]
      } else {
        // Two samples to one: three quarters of the one it stands on and one
        // quarter of the neighbour it leans towards, which for an even position
        // is the one before it and for an odd one the one after.
        let leans_left = x % 2 == 0
        let near = x / 2
        let far = if leans_left {
          clamp_index(near - 1, plane_width)
        } else {
          clamp_index(near + 1, plane_width)
        }
        let bias = if leans_left { 1 } else { 2 }
        wide[y * width + x] = ((
          plane[y * plane_width + near].to_int() * 3 +
          plane[y * plane_width + far].to_int() +
          bias
        ) >>
        2).to_byte()
      }
    }
  }
  if vy != 2 {
    let out : FixedArray[Byte] = FixedArray::make(width * height, b'\x00')
    for y in 0..<height {
      let row = clamp_index(y / vy, plane_height)
      for x in 0..<width {
        out[y * width + x] = wide[row * width + x]
      }
    }
    return out
  }
  let out : FixedArray[Byte] = FixedArray::make(width * height, b'\x00')
  for y in 0..<height {
    let leans_up = y % 2 == 0
    let near = y / 2
    let far = if leans_up {
      clamp_index(near - 1, plane_height)
    } else {
      clamp_index(near + 1, plane_height)
    }
    let bias = if leans_up { 1 } else { 2 }
    for x in 0..<width {
      out[y * width + x] = ((
        wide[near * width + x].to_int() * 3 +
        wide[far * width + x].to_int() +
        bias
      ) >>
      2).to_byte()
    }
  }
  out
}

///|
fn clamp_index(value : Int32, limit : Int32) -> Int32 {
  if value < 0 {
    0
  } else if value >= limit {
    limit - 1
  } else {
    value
  }
}
