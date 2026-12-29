// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// The frame header of a reduced still picture, and where its tile data begins.
fn read_frame(
  bits : Bits,
  seq : Sequence,
  length : Int32,
) -> Frame raise @raster.Refused {
  let disable_cdf_update = bits.bit() == 1
  let allow_screen_content = bits.bit() == 1
  if allow_screen_content {
    // force_integer_mv is adaptive here; a key frame sets it to one itself.
    ignore(bits.bit())
  }
  if seq.super_res {
    ignore(bits.bit())
  }
  let render = bits.bit() == 1
  if render {
    ignore(bits.bits(16))
    ignore(bits.bits(16))
  }
  let mut allow_intrabc = false
  if allow_screen_content {
    allow_intrabc = bits.bit() == 1
  }

  // Tiling. A still picture is usually one tile, but the number of tiles is in
  // the stream and the tile data cannot be found without reading it.
  let uniform = bits.bit() == 1
  if !uniform {
    raise @raster.Unsupported(at=0, got="a frame with non-uniform tiles")
  }
  let sbsz_log2 = 6 + (if seq.sb128 { 1 } else { 0 })
  let sbw = (seq.width + (64 << (if seq.sb128 { 1 } else { 0 })) - 1) >>
    sbsz_log2
  let sbh = (seq.height + (64 << (if seq.sb128 { 1 } else { 0 })) - 1) >>
    sbsz_log2
  let min_log2_cols = tile_log2(4096 >> sbsz_log2, sbw)
  let max_log2_cols = tile_log2(1, min_of(sbw, 64))
  let max_log2_rows = tile_log2(1, min_of(sbh, 64))
  let min_log2_tiles = max_of(
    tile_log2((4096 * 2304) >> (2 * sbsz_log2), sbw * sbh),
    min_log2_cols,
  )
  let mut log2_cols = min_log2_cols
  while log2_cols < max_log2_cols && bits.bit() == 1 {
    log2_cols = log2_cols + 1
  }
  let tile_w = 1 + ((sbw - 1) >> log2_cols)
  let cols = (sbw + tile_w - 1) / tile_w
  let min_log2_rows = max_of(min_log2_tiles - log2_cols, 0)
  let mut log2_rows = min_log2_rows
  while log2_rows < max_log2_rows && bits.bit() == 1 {
    log2_rows = log2_rows + 1
  }
  let tile_h = 1 + ((sbh - 1) >> log2_rows)
  let rows = (sbh + tile_h - 1) / tile_h
  let n_bytes = if log2_cols != 0 || log2_rows != 0 {
    ignore(bits.bits(log2_cols + log2_rows))
    bits.bits(2) + 1
  } else {
    0
  }
  // Quantiser.
  let yac = bits.bits(8)
  let ydc_delta = if bits.bit() == 1 { bits.signed(7) } else { 0 }
  let mut udc_delta = 0
  let mut uac_delta = 0
  let mut vdc_delta = 0
  let mut vac_delta = 0
  if !seq.monochrome {
    let diff_uv = if seq.separate_uv_delta_q { bits.bit() == 1 } else { false }
    udc_delta = if bits.bit() == 1 { bits.signed(7) } else { 0 }
    uac_delta = if bits.bit() == 1 { bits.signed(7) } else { 0 }
    if diff_uv {
      vdc_delta = if bits.bit() == 1 { bits.signed(7) } else { 0 }
      vac_delta = if bits.bit() == 1 { bits.signed(7) } else { 0 }
    } else {
      vdc_delta = udc_delta
      vac_delta = uac_delta
    }
  }
  let qm = bits.bit() == 1
  let mut qm_y = 0
  let mut qm_u = 0
  let mut qm_v = 0
  if qm {
    qm_y = bits.bits(4)
    qm_u = bits.bits(4)
    qm_v = if seq.separate_uv_delta_q { bits.bits(4) } else { qm_u }
  }
  // Segmentation.
  let segmentation = bits.bit() == 1
  if segmentation {
    // A key frame with error resilience has no primary reference, so the map
    // and the data are both updated and neither flag is in the stream.
    for _ in 0..<8 {
      if bits.bit() == 1 {
        ignore(bits.signed(9))
      }
      for _ in 0..<4 {
        if bits.bit() == 1 {
          ignore(bits.signed(7))
        }
      }
      if bits.bit() == 1 {
        ignore(bits.bits(3))
      }
      ignore(bits.bit())
      ignore(bits.bit())
    }
  }
  let all_lossless = yac == 0 &&
    ydc_delta == 0 &&
    udc_delta == 0 &&
    uac_delta == 0 &&
    vdc_delta == 0 &&
    vac_delta == 0
  // Per-superblock quantiser and loop-filter deltas.
  let mut delta_q_present = false
  let mut delta_q_res = 0
  let mut delta_lf_present = false
  let mut delta_lf_res = 0
  let mut delta_lf_multi = false
  if yac != 0 {
    if bits.bit() == 1 {
      delta_q_present = true
      delta_q_res = bits.bits(2)
      if !allow_intrabc && bits.bit() == 1 {
        delta_lf_present = true
        delta_lf_res = bits.bits(2)
        delta_lf_multi = bits.bit() == 1
      }
    }
  }
  // Loop filter.
  let mut lf_y0 = 0
  let mut lf_y1 = 0
  let mut lf_u = 0
  let mut lf_v = 0
  let mut sharpness = 0
  let mut mode_ref_delta_enabled = false
  // The reference's mode and reference deltas, which the stream only carries
  // when it changes them. The intra reference starts at one, which lifts every
  // level in an intra frame by one unless the frame says otherwise.
  let ref_delta : FixedArray[Int32] = FixedArray::from_array([
    1, 0, 0, 0, -1, 0, -1, -1,
  ])
  let mode_delta : FixedArray[Int32] = FixedArray::from_array([0, 0])
  if !all_lossless && !allow_intrabc {
    lf_y0 = bits.bits(6)
    lf_y1 = bits.bits(6)
    if !seq.monochrome && (lf_y0 != 0 || lf_y1 != 0) {
      lf_u = bits.bits(6)
      lf_v = bits.bits(6)
    }
    sharpness = bits.bits(3)
    // The two bits are read whether or not any level is set: the reference
    // does, and a stream whose levels are both nought still carries them.
    mode_ref_delta_enabled = bits.bit() == 1
    if mode_ref_delta_enabled && bits.bit() == 1 {
      for i in 0..<8 {
        if bits.bit() == 1 {
          ref_delta[i] = bits.signed(7)
        }
      }
      for i in 0..<2 {
        if bits.bit() == 1 {
          mode_delta[i] = bits.signed(7)
        }
      }
    }
  }
  // CDEF.
  let mut cdef_damping = 0
  let mut cdef_bits = 0
  let cdef_y : FixedArray[Int32] = FixedArray::make(8, 0)
  let cdef_uv : FixedArray[Int32] = FixedArray::make(8, 0)
  if !all_lossless && seq.cdef && !allow_intrabc {
    cdef_damping = bits.bits(2) + 3
    cdef_bits = bits.bits(2)
    for i in 0..<(1 << cdef_bits) {
      cdef_y[i] = bits.bits(6)
      if !seq.monochrome {
        cdef_uv[i] = bits.bits(6)
      }
    }
  }
  // Loop restoration. The sequence headers of these vectors have it off; a
  // stream that turns it on is refused rather than read with the wrong offsets.
  if seq.restoration && (!all_lossless || allow_intrabc) {
    raise @raster.Unsupported(at=0, got="a frame with loop restoration")
  }
  // The frame's transform mode, numbered the way the reference numbers it: a
  // lossless frame can only use four-by-four, otherwise the bit says whether the
  // size is the largest the block allows or chosen by a symbol per block.
  let txfm_mode = if all_lossless { 0 } else if bits.bit() == 1 { 2 } else { 1 }
  let reduced_txtp_set = bits.bit() == 1
  let _header_bytes = bits.align()
  if cols * rows > 1 {
    ignore(bits.bit()) // tile_start_and_end_present_flag
  }
  let tile_at = bits.align()
  {
    disable_cdf_update,
    allow_screen_content,
    allow_intrabc,
    uniform,
    cols,
    rows,
    n_bytes,
    yac,
    ydc_delta,
    udc_delta,
    uac_delta,
    vdc_delta,
    vac_delta,
    qm,
    qm_y,
    qm_u,
    qm_v,
    segmentation,
    delta_q_present,
    delta_q_res,
    delta_lf_present,
    delta_lf_res,
    delta_lf_multi,
    all_lossless,
    lf_y0,
    lf_y1,
    lf_u,
    lf_v,
    sharpness,
    mode_ref_delta_enabled,
    ref_delta,
    mode_delta,
    cdef_damping,
    cdef_bits,
    cdef_y,
    cdef_uv,
    txfm_mode,
    reduced_txtp_set,
    tile_at,
    tile_length: length - tile_at,
  }
}

///|
/// One OBU: its type and where its payload is.
priv struct Obu {
  kind : Int32
  at : Int32
  length : Int32
}

///|
/// An unsigned LEB128, as the OBU size is written.
fn read_leb(bytes : BytesView, at : Int32) -> (Int32, Int32) {
  let mut value = 0
  let mut shift = 0
  let mut cursor = at
  while true {
    let byte = bytes[cursor].to_int()
    cursor = cursor + 1
    value = value | ((byte & 0x7F) << shift)
    shift = shift + 7
    if (byte & 0x80) == 0 {
      break
    }
  }
  (value, cursor)
}

///|
fn read_obus(bytes : BytesView) -> Array[Obu] {
  let out : Array[Obu] = []
  let mut at = 0
  while at < bytes.length() {
    let head = bytes[at].to_int()
    at = at + 1
    let kind = (head >> 3) & 0xF
    let extension = (head >> 2) & 1
    let has_size = (head >> 1) & 1
    if extension != 0 {
      at = at + 1
    }
    let length = if has_size != 0 {
      let (size, next) = read_leb(bytes, at)
      at = next
      size
    } else {
      bytes.length() - at
    }
    out.push({ kind, at, length, })
    at = at + length
    if has_size == 0 {
      break
    }
  }
  out
}

///|
/// The picture's headers and the tile data they frame.
pub(all) struct Headers {
  sequence : Sequence
  frame : Frame
  tile : Bytes
}

///|
pub fn read_headers(item : Item) -> Headers raise @raster.Refused {
  let obus = read_obus(item.data)
  let mut sequence : Sequence? = None
  let mut headers : Headers? = None
  for obu in obus {
    let body = item.data.clamped_view(start=obu.at, end=obu.at + obu.length)
    if obu.kind == 1 {
      sequence = Some(read_sequence(Bits::new(body)))
    } else if obu.kind == 6 {
      let seq = match sequence {
        Some(value) => value
        None =>
          raise @raster.Unexpected(
            at=0,
            got="a frame before a sequence header",
            want="one first",
          )
      }
      let bits = Bits::new(body)
      let frame = read_frame(bits, seq, obu.length)
      let tile = body.clamped_view(start=frame.tile_at, end=obu.length)
      headers = Some({ sequence: seq, frame, tile: tile.to_owned(), })
    }
  }
  match headers {
    Some(value) => value
    None =>
      raise @raster.Unexpected(
        at=0,
        got="an AV1 stream with no frame",
        want="one",
      )
  }
}
