// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// The AV1 headers: OBU framing, the sequence header, and the uncompressed
// frame header of a reduced still picture.
//
// An AVIF still is one key frame. The sequence header says how large the
// picture's superblocks are and which tools the stream may use; the frame
// header says how the picture was quantised, tiled and filtered. Both are read
// a field at a time from a bit reader, most significant bit first, with a byte
// alignment at the end of each. Nothing here is predicted or guessed: a value
// that is not in the stream is the default the specification gives it.

///|
/// A bit reader over one OBU's payload.
priv struct Bits {
  data : BytesView
  mut pos : Int32
}

///|
fn Bits::new(data : BytesView) -> Bits {
  { data, pos: 0, }
}

///|
fn Bits::bit(self : Bits) -> Int32 {
  let byte = self.data[self.pos >> 3].to_int()
  let value = (byte >> (7 - (self.pos & 7))) & 1
  self.pos = self.pos + 1
  value
}

///|
fn Bits::bits(self : Bits, count : Int32) -> Int32 {
  let mut value = 0
  for _ in 0..<count {
    value = (value << 1) | self.bit()
  }
  value
}

///|
fn Bits::signed(self : Bits, count : Int32) -> Int32 {
  let value = self.bits(count)
  if (value & (1 << (count - 1))) != 0 {
    value - (1 << count)
  } else {
    value
  }
}

///|
/// Skip to the next byte boundary, and answer how many bytes were used.
fn Bits::align(self : Bits) -> Int32 {
  self.pos = (self.pos + 7) >> 3 << 3
  self.pos >> 3
}

///|
/// What the sequence header says about every frame that follows it.
pub(all) struct Sequence {
  profile : Int32
  still : Bool
  reduced : Bool
  width : Int32
  height : Int32
  width_n_bits : Int32
  height_n_bits : Int32
  sb128 : Bool
  filter_intra : Bool
  intra_edge_filter : Bool
  super_res : Bool
  cdef : Bool
  restoration : Bool
  hbd : Int32
  monochrome : Bool
  color_range : Bool
  ss_hor : Int32
  ss_ver : Int32
  chroma_position : Int32
  primaries : Int32
  transfer : Int32
  matrix : Int32
  separate_uv_delta_q : Bool
  film_grain : Bool
}

///|
fn read_sequence(bits : Bits) -> Sequence raise @raster.Refused {
  let profile = bits.bits(3)
  let still = bits.bit() == 1
  let reduced = bits.bit() == 1
  if !still || !reduced {
    raise @raster.Unsupported(
      at=0,
      got="an AV1 stream with a full sequence header",
    )
  }
  let _major = bits.bits(3)
  let _minor = bits.bits(2)
  let width_n_bits = bits.bits(4) + 1
  let height_n_bits = bits.bits(4) + 1
  let width = bits.bits(width_n_bits) + 1
  let height = bits.bits(height_n_bits) + 1
  let sb128 = bits.bit() == 1
  let filter_intra = bits.bit() == 1
  let intra_edge_filter = bits.bit() == 1
  let super_res = bits.bit() == 1
  let cdef = bits.bit() == 1
  let restoration = bits.bit() == 1
  let mut hbd = bits.bit()
  if profile == 2 && hbd == 1 {
    hbd = hbd + bits.bit()
  }
  let monochrome = if profile != 1 { bits.bit() == 1 } else { false }
  let described = bits.bit() == 1
  let primaries = if described { bits.bits(8) } else { 0 }
  let transfer = if described { bits.bits(8) } else { 0 }
  let matrix = if described { bits.bits(8) } else { 0 }
  let mut color_range = false
  let mut ss_hor = 0
  let mut ss_ver = 0
  let mut chroma_position = 0
  if monochrome {
    color_range = bits.bit() == 1
    ss_hor = 1
    ss_ver = 1
  } else {
    color_range = bits.bit() == 1
    if profile == 0 {
      ss_hor = 1
      ss_ver = 1
    } else if profile == 1 {
      ss_hor = 0
      ss_ver = 0
    } else if hbd == 2 {
      ss_hor = bits.bit()
      if ss_hor == 1 {
        ss_ver = bits.bit()
      }
    } else {
      ss_hor = 1
    }
    if ss_hor == 1 && ss_ver == 1 {
      chroma_position = bits.bits(2)
    }
  }
  let separate_uv_delta_q = if monochrome { false } else { bits.bit() == 1 }
  let film_grain = bits.bit() == 1
  {
    profile,
    still,
    reduced,
    width,
    height,
    width_n_bits,
    height_n_bits,
    sb128,
    filter_intra,
    intra_edge_filter,
    super_res,
    cdef,
    restoration,
    hbd,
    monochrome,
    color_range,
    ss_hor,
    ss_ver,
    chroma_position,
    primaries,
    transfer,
    matrix,
    separate_uv_delta_q,
    film_grain,
  }
}

///|
/// What the frame header says about the one picture in a still AVIF.
pub(all) struct Frame {
  disable_cdf_update : Bool
  allow_screen_content : Bool
  allow_intrabc : Bool
  uniform : Bool
  cols : Int32
  rows : Int32
  n_bytes : Int32
  yac : Int32
  ydc_delta : Int32
  udc_delta : Int32
  uac_delta : Int32
  vdc_delta : Int32
  vac_delta : Int32
  qm : Bool
  qm_y : Int32
  qm_u : Int32
  qm_v : Int32
  segmentation : Bool
  delta_q_present : Bool
  delta_q_res : Int32
  delta_lf_present : Bool
  delta_lf_res : Int32
  delta_lf_multi : Bool
  all_lossless : Bool
  lf_y0 : Int32
  lf_y1 : Int32
  lf_u : Int32
  lf_v : Int32
  sharpness : Int32
  mode_ref_delta_enabled : Bool
  ref_delta : FixedArray[Int32]
  mode_delta : FixedArray[Int32]
  cdef_damping : Int32
  cdef_bits : Int32
  cdef_y : FixedArray[Int32]
  cdef_uv : FixedArray[Int32]
  txfm_mode : Int32
  reduced_txtp_set : Bool
  tile_at : Int32
  tile_length : Int32
}

///|
/// `tile_log2(sz, tgt)`: the smallest k with `sz << k >= tgt`.
fn tile_log2(size : Int32, target : Int32) -> Int32 {
  let mut k = 0
  while size << k < target {
    k = k + 1
  }
  k
}

///|
fn min_of(a : Int32, b : Int32) -> Int32 {
  if a < b {
    a
  } else {
    b
  }
}

///|
fn max_of(a : Int32, b : Int32) -> Int32 {
  if a > b {
    a
  } else {
    b
  }
}
