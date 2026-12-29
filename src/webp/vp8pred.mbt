// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Read one macroblock's residuals into `coeffs`, and answer how many of each
/// block's coefficients are non-zero, two bits per block.
///
/// The prediction context for a block is not its own history but its
/// neighbours': whether the block above and the block to the left had
/// coefficients at all. `nz_top` holds that per macroblock column — the low four
/// bits for luma, the rest for chroma — and `nz_left` the same for the column to
/// the left, reset at the start of each row.
///
/// A sixteen-by-sixteen block is coded twice over: its sixteen DCs are collected
/// into one block of their own and transformed with a Walsh-Hadamard, and the
/// sixteen AC-only blocks are then coded starting at coefficient one, because
/// their DC is already in the other block. That is what `first` means.
fn read_residuals(
  coder : Coder,
  frame : Frame,
  segment : Int32,
  i4x4 : Bool,
  mb_x : Int32,
  nz_top : FixedArray[Int32],
  nz_dc_top : FixedArray[Int32],
  nz_left : FixedArray[Int32],
  coeffs : FixedArray[Int32],
) -> (Int32, Int32) {
  for i in 0..<384 {
    coeffs[i] = 0
  }
  let mut first = 0
  let mut kind = 3
  if !i4x4 {
    let dc : FixedArray[Int32] = FixedArray::make(16, 0)
    let context = nz_dc_top[mb_x] + nz_left[1]
    let nz = read_coefficients(
      coder,
      frame,
      1,
      context,
      frame.y2dc[segment],
      frame.y2ac[segment],
      0,
      dc,
      0,
    )
    nz_dc_top[mb_x] = if nz > 0 { 1 } else { 0 }
    nz_left[1] = nz_dc_top[mb_x]
    if nz > 1 {
      transform_wht(dc, coeffs)
    } else {
      let flat = (dc[0] + 3) >> 3
      for i in 0..<16 {
        coeffs[16 * i] = flat
      }
    }
    first = 1
    kind = 0
  }
  let old = nz_top[mb_x]
  let mut tnz = old & 0x0F
  let mut lnz = nz_left[0] & 0x0F
  let mut non_zero_y = 0
  for y in 0..<4 {
    let mut l = lnz & 1
    let mut bits = 0
    for x in 0..<4 {
      let block = 4 * y + x
      let nz = read_coefficients(
        coder,
        frame,
        kind,
        l + (tnz & 1),
        frame.y1dc[segment],
        frame.y1ac[segment],
        first,
        coeffs,
        16 * block,
      )
      l = if nz > first { 1 } else { 0 }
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
  let mut non_zero_uv = 0
  for plane in 0..<2 {
    let mut ctnz = (old >> (4 + 2 * plane)) & 3
    let mut clnz = (nz_left[0] >> (4 + 2 * plane)) & 3
    let mut bits = 0
    for y in 0..<2 {
      let mut l = clnz & 1
      for x in 0..<2 {
        let block = 2 * y + x
        let offset = 256 + 64 * plane + 16 * block
        let nz = read_coefficients(
          coder,
          frame,
          2,
          l + (ctnz & 1),
          frame.uvdc[segment],
          frame.uvac[segment],
          0,
          coeffs,
          offset,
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
    non_zero_uv = non_zero_uv | (bits << (8 * plane))
    top_out = top_out | (ctnz << 4 << (2 * plane))
    left_out = left_out | ((clnz & 0xF0) << (2 * plane))
  }
  nz_top[mb_x] = top_out
  nz_left[0] = left_out
  (non_zero_y, non_zero_uv)
}

// ---------------------------------------------------------------------------
// The partitions

///|
/// The token partitions. The first partition, the one the modes are in, is
/// already open; this opens the rest, whose sizes are three bytes each and whose
/// last one runs to the end of the payload.
fn read_partitions(
  payload : BytesView,
  from : Int32,
  count : Int32,
) -> FixedArray[Coder] raise @raster.Refused {
  let parts : FixedArray[Coder] = FixedArray::make(
    count,
    Coder::new(payload, 0, 0),
  )
  let tail = count - 1
  if from + 3 * tail > payload.length() {
    raise @raster.Truncated(
      at=payload.length(),
      want=from + 3 * tail - payload.length(),
    )
  }
  let mut start = from + 3 * tail
  let mut left = payload.length() - start
  for p in 0..<tail {
    let size = payload[from + 3 * p].to_int() |
      (payload[from + 3 * p + 1].to_int() << 8) |
      (payload[from + 3 * p + 2].to_int() << 16)
    let size = if size > left { left } else { size }
    parts[p] = Coder::new(payload, start, start + size)
    start = start + size
    left = left - size
  }
  parts[tail] = Coder::new(payload, start, payload.length())
  parts
}

// ---------------------------------------------------------------------------
// Colour

///|
/// One sample, clipped the way the reference clips it: the fixed-point value
/// carries six fractional bits, and anything outside the byte range saturates.
fn clip8(value : Int32) -> Byte {
  if value < 0 {
    b'\x00'
  } else if value > 16383 {
    b'\xff'
  } else {
    (value >> 6).to_byte()
  }
}

///|
/// Three samples from one luma and two chroma, BT.601 with the coefficients in
/// 16-bit fixed point: 1.164 for luma, 1.596 for red from V, 0.813 and 0.391 for
/// green, 2.018 for blue from U.
fn rgb(
  out : FixedArray[Byte],
  at : Int32,
  y : Int32,
  u : Int32,
  v : Int32,
) -> Unit {
  let luma = (y * 19077) >> 8
  out[at] = clip8(luma + ((v * 26149) >> 8) - 14234)
  out[at + 1] = clip8(luma - ((u * 6419) >> 8) - ((v * 13320) >> 8) + 8708)
  out[at + 2] = clip8(luma + ((u * 33050) >> 8) - 17685)
}

///|
/// Write one or two rows of RGB, interpolating the chroma between the two rows
/// it sits between.
///
/// This is the "fancy" upsampling the reference decoder does: a chroma sample
/// covers two luma rows and two columns, and rather than repeat it four times,
/// each output pixel takes a weighted average of the nearest two-by-two block —
/// 9/16 for the sample it belongs to, 3/16 for the two beside it, 1/16 for the
/// diagonal. On a smooth gradient that is the difference between a picture and
/// a mosaic.
///
/// The first row of the picture has no chroma row above it, and the last row of
/// an even-height picture has none below; both are handled by using the one row
/// there is twice, which is what the reference does by mirroring.
fn emit_rows(
  out : FixedArray[Byte],
  width : Int32,
  planes : Planes,
  y_top : Int32,
  y_bottom : Int32,
  c_top : Int32,
  c_bottom : Int32,
) -> Unit {
  let sy = planes.sy
  let sc = planes.sc
  let row = y_top * width * 3
  let low = if y_bottom >= 0 { y_bottom * width * 3 } else { 0 }
  let mut tl_u = planes.u[at(sc, 0, c_top)]
  let mut tl_v = planes.v[at(sc, 0, c_top)]
  let mut l_u = planes.u[at(sc, 0, c_bottom)]
  let mut l_v = planes.v[at(sc, 0, c_bottom)]
  rgb(
    out,
    row,
    planes.y[at(sy, 0, y_top)],
    (3 * tl_u + l_u + 2) >> 2,
    (3 * tl_v + l_v + 2) >> 2,
  )
  if y_bottom >= 0 {
    rgb(
      out,
      low,
      planes.y[at(sy, 0, y_bottom)],
      (3 * l_u + tl_u + 2) >> 2,
      (3 * l_v + tl_v + 2) >> 2,
    )
  }
  let last = (width - 1) >> 1
  for x in 1..<(last + 1) {
    let t_u = planes.u[at(sc, x, c_top)]
    let t_v = planes.v[at(sc, x, c_top)]
    let here_u = planes.u[at(sc, x, c_bottom)]
    let here_v = planes.v[at(sc, x, c_bottom)]
    let sum_u = tl_u + t_u + l_u + here_u + 8
    let sum_v = tl_v + t_v + l_v + here_v + 8
    let near_u = (sum_u + 2 * (t_u + l_u)) >> 3
    let near_v = (sum_v + 2 * (t_v + l_v)) >> 3
    let far_u = (sum_u + 2 * (tl_u + here_u)) >> 3
    let far_v = (sum_v + 2 * (tl_v + here_v)) >> 3
    rgb(
      out,
      row + (2 * x - 1) * 3,
      planes.y[at(sy, 2 * x - 1, y_top)],
      (near_u + tl_u) >> 1,
      (near_v + tl_v) >> 1,
    )
    rgb(
      out,
      row + 2 * x * 3,
      planes.y[at(sy, 2 * x, y_top)],
      (far_u + t_u) >> 1,
      (far_v + t_v) >> 1,
    )
    if y_bottom >= 0 {
      rgb(
        out,
        low + (2 * x - 1) * 3,
        planes.y[at(sy, 2 * x - 1, y_bottom)],
        (far_u + l_u) >> 1,
        (far_v + l_v) >> 1,
      )
      rgb(
        out,
        low + 2 * x * 3,
        planes.y[at(sy, 2 * x, y_bottom)],
        (near_u + here_u) >> 1,
        (near_v + here_v) >> 1,
      )
    }
    tl_u = t_u
    tl_v = t_v
    l_u = here_u
    l_v = here_v
  }
  if width % 2 == 0 && width > 1 {
    let column = (width - 1) * 3
    let u = (3 * tl_u + l_u + 2) >> 2
    let v = (3 * tl_v + l_v + 2) >> 2
    rgb(out, row + column, planes.y[at(sy, width - 1, y_top)], u, v)
    if y_bottom >= 0 {
      rgb(
        out,
        low + column,
        planes.y[at(sy, width - 1, y_bottom)],
        (3 * l_u + tl_u + 2) >> 2,
        (3 * l_v + tl_v + 2) >> 2,
      )
    }
  }
}
