// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// The planes as the library's three-byte pixels.
fn to_rgb_image(
  planes : Planes,
  width : Int32,
  height : Int32,
) -> @raster.Image raise @raster.Refused {
  let out : FixedArray[Byte] = FixedArray::make(width * height * 3, b'\x00')
  emit_rows(out, width, planes, 0, -1, 0, 0)
  let mut pair = 0
  while 2 * pair + 2 < height {
    emit_rows(out, width, planes, 2 * pair + 1, 2 * pair + 2, pair, pair + 1)
    pair = pair + 1
  }
  if height % 2 == 0 && height > 1 {
    emit_rows(
      out,
      width,
      planes,
      height - 1,
      -1,
      height / 2 - 1,
      height / 2 - 1,
    )
  }
  @raster.Image::of(
    width,
    height,
    @raster.PixelFormat::Rgb8,
    Bytes::from_array(out.clamped_view()),
  )
}

// ---------------------------------------------------------------------------
// The frame

///|
/// The image in a VP8 payload: a frame header, then the compressed frame.
///
/// The header is in the first partition, interleaved with the macroblock modes;
/// the coefficients are spread over up to eight partitions, one per row of
/// macroblocks in rotation, which is what lets a decoder read them in parallel.
pub fn decode_lossy(
  payload : BytesView,
  limits : @raster.Limits,
) -> @raster.Image raise @raster.Refused {
  if payload.length() < 10 {
    raise @raster.Truncated(at=payload.length(), want=10 - payload.length())
  }
  let tag = payload[0].to_int() |
    (payload[1].to_int() << 8) |
    (payload[2].to_int() << 16)
  if (tag & 1) == 1 {
    raise @raster.Unsupported(
      at=0,
      got="an interframe, which a WebP never holds",
    )
  }
  if ((tag >> 1) & 7) > 3 {
    raise @raster.Unexpected(
      at=0,
      got="a profile above three",
      want="a key frame",
    )
  }
  if ((tag >> 4) & 1) == 0 {
    raise @raster.Unexpected(
      at=0,
      got="a frame that is not for display",
      want="a frame that is",
    )
  }
  let partition_length = tag >> 5
  if payload[3].to_int() != 0x9D ||
    payload[4].to_int() != 0x01 ||
    payload[5].to_int() != 0x2A {
    raise @raster.Unexpected(
      at=3,
      got=@raster.hex(payload, 3, 3),
      want="the 9d 01 2a that starts a key frame",
    )
  }
  let width = ((payload[7].to_int() << 8) | payload[6].to_int()) & 0x3FFF
  let height = ((payload[9].to_int() << 8) | payload[8].to_int()) & 0x3FFF
  if width == 0 || height == 0 {
    raise @raster.Unexpected(
      at=6,
      got="a picture with a zero side",
      want="a picture with a width and a height",
    )
  }
  limits.check(width, height)
  let frame = Frame::new(width, height)
  let first_end = 10 + partition_length
  if first_end > payload.length() {
    raise @raster.Truncated(
      at=payload.length(),
      want=first_end - payload.length(),
    )
  }
  let coder = Coder::new(payload, 10, first_end)
  ignore(coder.flag()) // colour space, which is always BT.601 here
  ignore(coder.flag()) // clamping, which no decoder has to honour
  read_segment_header(coder, frame)
  read_filter_header(coder, frame)
  let parts = read_partitions(payload, first_end, 1 << coder.literal(2))
  read_quant(coder, frame)
  ignore(coder.flag()) // whether the probabilities below are updated
  read_coefficient_probs(coder, frame)

  let mb_w = frame.mb_w
  let mb_h = frame.mb_h
  let sy = mb_w * 16 + 16
  let sc = mb_w * 8 + 16
  let ph = mb_h * 16
  let ch = mb_h * 8
  let py = FixedArray::make((ph + 2) * sy, 0)
  let pu = FixedArray::make((ch + 2) * sc, 0)
  let pv = FixedArray::make((ch + 2) * sc, 0)
  fill_border(py, sy, mb_w * 16, ph)
  fill_border(pu, sc, mb_w * 8, ch)
  fill_border(pv, sc, mb_w * 8, ch)
  let planes : Planes = { y: py, u: pu, v: pv, sy, sc, }

  let top = FixedArray::make(4 * mb_w, 0)
  let left = FixedArray::make(4, 0)
  let modes = FixedArray::make(20, 0)
  let coeffs = FixedArray::make(384, 0)
  let nz_top = FixedArray::make(mb_w, 0)
  let nz_dc_top = FixedArray::make(mb_w, 0)
  let nz_left = FixedArray::make(2, 0)
  let segments = FixedArray::make(mb_w * mb_h, 0)
  let small = FixedArray::make(mb_w * mb_h, false)
  let filtered = FixedArray::make(mb_w * mb_h, false)

  for mb_y in 0..<mb_h {
    for i in 0..<4 {
      left[i] = 0
    }
    nz_left[0] = 0
    nz_left[1] = 0
    let tokens = parts[mb_y % parts.length()]
    for mb_x in 0..<mb_w {
      read_modes(coder, frame, top, left, mb_x, modes)
      let i4x4 = modes[16] < 0
      let mut non_zero_y = 0
      let mut non_zero_uv = 0
      if modes[18] == 1 {
        nz_top[mb_x] = 0
        nz_left[0] = 0
        if !i4x4 {
          nz_dc_top[mb_x] = 0
          nz_left[1] = 0
        }
      } else {
        let (y, uv) = read_residuals(
          tokens,
          frame,
          modes[19],
          i4x4,
          mb_x,
          nz_top,
          nz_dc_top,
          nz_left,
          coeffs,
        )
        non_zero_y = y
        non_zero_uv = uv
      }
      reconstruct(
        frame, planes, coeffs, modes, non_zero_y, non_zero_uv, mb_x, mb_y,
      )
      let index = mb_y * mb_w + mb_x
      segments[index] = modes[19]
      small[index] = i4x4
      filtered[index] = i4x4 || modes[18] == 0
    }
  }

  // The filter runs over the whole frame once it is reconstructed, in the same
  // order a row-at-a-time decoder would: each edge sees the one above and the
  // one to the left already filtered, and the ones below and to the right not.
  if frame.filter_type > 0 {
    for mb_y in 0..<mb_h {
      for mb_x in 0..<mb_w {
        let index = mb_y * mb_w + mb_x
        filter_macroblock(
          frame,
          planes,
          strength_for(frame, segments[index], small[index]),
          filtered[index],
          mb_x,
          mb_y,
        )
      }
    }
  }
  to_rgb_image(planes, width, height)
}

// ---------------------------------------------------------------------------
// The alpha channel, which VP8 does not have

///|
/// The alpha plane that travels beside a lossy picture.
///
/// VP8 codes no alpha, so a transparent lossy WebP carries a separate `ALPH`
/// chunk: one byte saying how it is stored, then the plane — raw, or compressed
/// with the *lossless* codec, in which case the samples sit in its green channel
/// — then a filter along each row, the same idea as PNG's and undone the same
/// way. The result is one byte per pixel, which is all an alpha channel is.
pub fn decode_alpha(
  payload : BytesView,
  width : Int32,
  height : Int32,
  limits : @raster.Limits,
) -> Bytes raise @raster.Refused {
  if payload.length() < 1 {
    raise @raster.Truncated(at=0, want=1)
  }
  let header = payload[0].to_int()
  let compression = header & 0x03
  let filtering = (header >> 2) & 0x03
  let count = width * height
  let plane : FixedArray[Int32] = FixedArray::make(count, 0)
  if compression == 0 {
    if payload.length() < 1 + count {
      raise @raster.Truncated(
        at=payload.length(),
        want=1 + count - payload.length(),
      )
    }
    for index in 0..<count {
      plane[index] = payload[1 + index].to_int()
    }
  } else if compression == 1 {
    let image = decode_lossless_stream(
      payload.clamped_view(start=1, end=payload.length()),
      width,
      height,
      limits,
    )
    if image.width != width || image.height != height {
      raise @raster.Unexpected(
        at=1,
        got="an alpha plane \{image.width} by \{image.height}",
        want="one the size of the picture, \{width} by \{height}",
      )
    }
    for index in 0..<count {
      plane[index] = image.pixels[index * 4 + 1].to_int()
    }
  } else {
    raise @raster.Unsupported(
      at=0,
      got="an alpha compression of \{compression}",
    )
  }
  let stride = width
  for y in 0..<height {
    let base = y * stride
    if filtering == 0 {
      continue
    }
    if y == 0 || filtering == 1 {
      // The first row has no row above it to lean on, so a horizontal filter
      // and the first row of any filter behave alike: a running sum from zero.
      let mut previous = if y == 0 { 0 } else { plane[base - stride] }
      for x in 0..<stride {
        previous = (previous + plane[base + x]) & 0xFF
        plane[base + x] = previous
      }
    } else if filtering == 2 {
      for x in 0..<stride {
        plane[base + x] = (plane[base - stride + x] + plane[base + x]) & 0xFF
      }
    } else {
      let mut above = plane[base - stride]
      let mut corner = above
      let mut left = above
      for x in 0..<stride {
        above = plane[base - stride + x]
        let predicted = clamp(left + above - corner, 0, 255)
        left = (plane[base + x] + predicted) & 0xFF
        corner = above
        plane[base + x] = left
      }
    }
  }
  let out : FixedArray[Byte] = FixedArray::make(count, b'\x00')
  for index in 0..<count {
    out[index] = plane[index].to_byte()
  }
  Bytes::from_array(out.clamped_view())
}

///|
/// A picture and its alpha channel as one image with four samples per pixel.
fn with_alpha(
  image : @raster.Image,
  alpha : Bytes,
) -> @raster.Image raise @raster.Refused {
  let width = image.width
  let height = image.height
  let out : FixedArray[Byte] = FixedArray::make(width * height * 4, b'\xff')
  for y in 0..<height {
    let row = image.row(y).to_owned()
    for x in 0..<width {
      out[(y * width + x) * 4] = row[x * 3]
      out[(y * width + x) * 4 + 1] = row[x * 3 + 1]
      out[(y * width + x) * 4 + 2] = row[x * 3 + 2]
      out[(y * width + x) * 4 + 3] = alpha[y * width + x]
    }
  }
  @raster.Image::of(
    width,
    height,
    @raster.PixelFormat::Rgba8,
    Bytes::from_array(out.clamped_view()),
  )
}
