// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Reading JPEG.
//
// The file is a list of markers: quantisation tables, Huffman tables, a frame
// header that says how many components there are and how they are subsampled,
// and one or more scans. A scan is entropy-coded — a bit stream with no byte
// alignment, and an escape for the byte that would otherwise look like a marker —
// and it decodes to coefficients, not pixels. Pixels come at the end, one inverse
// cosine transform per eight by eight block.
//
// Progressive files split one image across several scans: the first sends the
// high bits of every coefficient, later ones refine them. That is why the
// coefficients are kept for the whole image before anything is transformed: a
// baseline file could be decoded a block at a time, a progressive one cannot.

///|
/// One component: its sampling, its tables, and where its coefficients live.
priv struct Component {
  id : Int32
  h : Int32
  v : Int32
  quant : Int32
  blocks_w : Int32
  blocks_h : Int32
  coeffs : FixedArray[Int32]
  mut predictor : Int32
}

///|
/// A Huffman table, as the canonical code the standard defines: how many codes
/// there are of each length, and the symbols in code order.
priv struct Huffman {
  counts : Array[Int32]
  symbols : Array[Int32]
}

///|
/// A quantisation table, in the zig-zag order the file stores it.
priv struct Quant {
  values : Array[Int32]
}

///|
/// A component as it appears in a scan header.
priv struct ScanComponent {
  index : Int32
  dc : Int32
  ac : Int32
}

///|
/// Something that lives across blocks rather than inside one: the run of empty
/// blocks an end-of-band code stands for.
priv struct ScanState {
  mut eob_run : Int32
}

///|
/// What a scan header says.
priv struct Scan {
  components : Array[ScanComponent]
  start : Int32
  end : Int32
  high : Int32
  low : Int32
}

///|
/// The image in a JPEG file.
///
/// With `orient=true` the pixels are rearranged to match the EXIF orientation,
/// which is what a viewer does; without it they are as stored.
pub fn decode(
  bytes : BytesView,
  limits? : @raster.Limits,
  orient? : Bool,
) -> @raster.Image raise @raster.Refused {
  let limits = limits.unwrap_or(@raster.Limits::default())
  let image = decode_full(bytes, limits)
  if orient.unwrap_or(false) {
    match exif_orientation(bytes) {
      Some(orientation) => apply_orientation(image, orientation)
      None => image
    }
  } else {
    image
  }
}

///|
fn decode_full(
  bytes : BytesView,
  limits : @raster.Limits,
) -> @raster.Image raise @raster.Refused {
  if bytes.length() < 4 ||
    bytes[0].to_int() != 0xFF ||
    bytes[1].to_int() != 0xD8 {
    raise @raster.Unknown(at=0, got=@raster.hex(bytes, 0, 2))
  }
  let quants : Array[Quant?] = [None, None, None, None]
  let dc_tables : Array[Huffman?] = [None, None, None, None]
  let ac_tables : Array[Huffman?] = [None, None, None, None]
  let mut width = 0
  let mut height = 0
  let components : Array[Component] = []
  let mut hmax = 1
  let mut vmax = 1
  let mut restart_interval = 0
  let mut position = 2
  while position + 3 < bytes.length() {
    if bytes[position].to_int() != 0xFF {
      position = position + 1
      continue
    }
    let marker = bytes[position + 1].to_int()
    if marker == 0xD8 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7) {
      position = position + 2
      continue
    }
    if marker == 0xD9 {
      break
    }
    let length = bytes[position + 2].to_int() * 256 +
      bytes[position + 3].to_int()
    if length < 2 || position + 2 + length > bytes.length() {
      raise @raster.Truncated(at=position, want=length)
    }
    let body = bytes.clamped_view(start=position + 4, end=position + 2 + length)
    match marker {
      0xDB => read_quantisation(body, quants)
      0xC4 => read_huffman(body, dc_tables, ac_tables)
      0xC0 | 0xC1 | 0xC2 => {
        let frame = read_frame(body)
        width = frame.width
        height = frame.height
        hmax = frame.hmax
        vmax = frame.vmax
        components.clear()
        for component in frame.components {
          components.push(component)
        }
      }
      0xDD => {
        if body.length() < 2 {
          raise @raster.Truncated(at=position, want=2)
        }
        restart_interval = body[0].to_int() * 256 + body[1].to_int()
      }
      0xDA => {
        if components.is_empty() {
          raise @raster.Unexpected(
            at=position,
            got="a scan before the frame",
            want="a SOF marker first",
          )
        }
        let scan = read_scan(body, components)
        decode_scan(
          bytes,
          position + 2 + length,
          scan,
          components,
          dc_tables,
          ac_tables,
          restart_interval,
          width,
          height,
          hmax,
          vmax,
        )
        // Skip whatever the entropy decoder left behind, up to the next marker.
        position = skip_scan(bytes, position + 2 + length)
        continue
      }
      _ => ()
    }
    position = position + 2 + length
  }
  if width == 0 || height == 0 {
    raise @raster.Unexpected(at=0, got="no frame header", want="a SOF marker")
  }
  limits.check(width, height)
  assemble(components, width, height, hmax, vmax, quants)
}

///|
/// The end of an entropy-coded segment: the next marker that is not a stuffed
/// zero and not a restart.
fn skip_scan(bytes : BytesView, from : Int32) -> Int32 {
  let mut position = from
  while position + 1 < bytes.length() {
    if bytes[position].to_int() == 0xFF {
      let marker = bytes[position + 1].to_int()
      if marker != 0x00 && !(marker >= 0xD0 && marker <= 0xD7) {
        return position
      }
      position = position + 2
    } else {
      position = position + 1
    }
  }
  bytes.length()
}

///|
/// The frame header.
priv struct FrameInfo {
  width : Int32
  height : Int32
  hmax : Int32
  vmax : Int32
  components : Array[Component]
}

///|
fn read_frame(body : BytesView) -> FrameInfo raise @raster.Refused {
  if body.length() < 6 {
    raise @raster.Truncated(at=0, want=6)
  }
  let precision = body[0].to_int()
  if precision != 8 {
    raise @raster.Unsupported(at=0, got="\{precision}-bit samples")
  }
  let height = body[1].to_int() * 256 + body[2].to_int()
  let width = body[3].to_int() * 256 + body[4].to_int()
  let count = body[5].to_int()
  if count == 0 || count > 4 {
    raise @raster.Unexpected(
      at=5,
      got="\{count} components",
      want="one to four",
    )
  }
  if body.length() < 6 + count * 3 {
    raise @raster.Truncated(at=6, want=6 + count * 3)
  }
  let components : Array[Component] = []
  let mut hmax = 1
  let mut vmax = 1
  for index in 0..<count {
    let at = 6 + index * 3
    let sampling = body[at + 1].to_int()
    let h = (sampling >> 4) & 0x0F
    let v = sampling & 0x0F
    if h == 0 || v == 0 || h > 4 || v > 4 {
      raise @raster.Unexpected(
        at=at + 1,
        got="sampling \{h}x\{v}",
        want="one to four each way",
      )
    }
    if h > hmax {
      hmax = h
    }
    if v > vmax {
      vmax = v
    }
    components.push({
      id: body[at].to_int(),
      h,
      v,
      quant: body[at + 2].to_int(),
      blocks_w: 0,
      blocks_h: 0,
      coeffs: FixedArray::make(0, 0),
      predictor: 0,
    })
  }
  let mcu_w = (width + 8 * hmax - 1) / (8 * hmax)
  let mcu_h = (height + 8 * vmax - 1) / (8 * vmax)
  for index in 0..<components.length() {
    let component = components[index]
    let blocks_w = mcu_w * component.h
    let blocks_h = mcu_h * component.v
    components[index] = {
      id: component.id,
      h: component.h,
      v: component.v,
      quant: component.quant,
      blocks_w,
      blocks_h,
      coeffs: FixedArray::make(blocks_w * blocks_h * 64, 0),
      predictor: 0,
    }
  }
  { width, height, hmax, vmax, components, }
}

///|
fn read_quantisation(
  body : BytesView,
  quants : Array[Quant?],
) -> Unit raise @raster.Refused {
  let mut position = 0
  while position < body.length() {
    let header = body[position].to_int()
    let precision = header >> 4
    let index = header & 0x0F
    position = position + 1
    if index > 3 {
      raise @raster.Unexpected(
        at=position,
        got="table \{index}",
        want="a table below four",
      )
    }
    // The file lists the values in zig-zag order; keep them by the coefficient
    // they belong to, which is the order the transform works in.
    let values : Array[Int32] = []
    for _ in 0..<64 {
      values.push(0)
    }
    if precision == 0 {
      if position + 64 > body.length() {
        raise @raster.Truncated(at=position, want=64)
      }
      for step in 0..<64 {
        values[zigzag(step)] = body[position + step].to_int()
      }
      position = position + 64
    } else {
      if position + 128 > body.length() {
        raise @raster.Truncated(at=position, want=128)
      }
      for step in 0..<64 {
        values[zigzag(step)] = body[position + step * 2].to_int() * 256 +
          body[position + step * 2 + 1].to_int()
      }
      position = position + 128
    }
    quants[index] = Some({ values, })
  }
}
