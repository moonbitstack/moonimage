// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// The tile: the partition tree, the block syntax under it, and the samples the
// blocks end up holding.
//
// A tile is decoded as a tree of partitions. Each superblock is asked how it
// divides — in half across, in half down, into four, into ten — and each of the
// pieces is asked the same question until the pieces are small enough or it says
// no. Only then is a block's own syntax read: whether it has coefficients at
// all, how it is predicted, which transform it uses, and what those coefficients
// are.
//
// The neighbours are what most of that syntax is conditioned on, so they are
// kept the way the reference keeps them: one set of arrays for the row above and
// one for the column to the left, indexed by the position within the current
// hundred and twenty-eight pixels, and reset at the start of every superblock
// row on the left and every frame on the top.
//
// A prediction may read a neighbour only if that neighbour has already been
// reconstructed, and "already" is not a property of the frame but of the decode
// order: the block above and to the right of a block in the same superblock is
// decoded after it, so it is not an edge. The reference carries that around in a
// tree of edge flags threaded through the partition recursion; here it is kept
// as one bit per four-pixel square, set as each transform block is written, which
// is the same information and cannot get out of step with the samples.

///|
/// The neighbour state along one edge of the block being decoded.
pub(all) struct Ctx {
  mode : FixedArray[Int32]
  lcoef : FixedArray[Int32]
  ccoef0 : FixedArray[Int32]
  ccoef1 : FixedArray[Int32]
  seg_pred : FixedArray[Int32]
  skip : FixedArray[Int32]
  skip_mode : FixedArray[Int32]
  intra : FixedArray[Int32]
  tx_intra : FixedArray[Int32]
  tx : FixedArray[Int32]
  uvmode : FixedArray[Int32]
  pal_sz : FixedArray[Int32]
  partition : FixedArray[Int32]
}

///|
fn Ctx::new() -> Ctx {
  {
    mode: FixedArray::make(32, 0),
    lcoef: FixedArray::make(32, 0x40),
    ccoef0: FixedArray::make(32, 0x40),
    ccoef1: FixedArray::make(32, 0x40),
    seg_pred: FixedArray::make(32, 0),
    skip: FixedArray::make(32, 0),
    skip_mode: FixedArray::make(32, 0),
    intra: FixedArray::make(32, 1),
    tx_intra: FixedArray::make(32, -1),
    tx: FixedArray::make(32, 4),
    uvmode: FixedArray::make(32, 0),
    pal_sz: FixedArray::make(32, 0),
    partition: FixedArray::make(16, 0),
  }
}

///|
fn Ctx::reset(self : Ctx) -> Unit {
  for i in 0..<32 {
    self.mode[i] = 0
    self.lcoef[i] = 0x40
    self.ccoef0[i] = 0x40
    self.ccoef1[i] = 0x40
    self.seg_pred[i] = 0
    self.skip[i] = 0
    self.skip_mode[i] = 0
    self.intra[i] = 1
    self.tx_intra[i] = -1
    self.tx[i] = 4
    self.uvmode[i] = 0
    self.pal_sz[i] = 0
  }
  for i in 0..<16 {
    self.partition[i] = 0
  }
}

///|
/// Everything one tile's decoding needs: the bit reader, the frame's copy of the
/// probability tables, the samples, and the state of the block being read.
pub(all) struct Tile {
  msac : Msac
  cdf : FixedArray[Int32]
  fb : FrameBuffer
  seq : Sequence
  frame : Frame
  bw : Int32
  bh : Int32
  mut bx : Int32
  mut by : Int32
  above : Array[Ctx]
  left : Ctx
  decoded_y : FixedArray[Int32]
  decoded_uv : FixedArray[Int32]
  cf : FixedArray[Int32]
  levels : FixedArray[Int32]
  edges : FixedArray[Byte]
  block : FixedArray[Byte]
  ac : FixedArray[Int32]
  dq : FixedArray[Int32]
  txw_map : FixedArray[Int32]
  txh_map : FixedArray[Int32]
  uv_txw_map : FixedArray[Int32]
  uv_txh_map : FixedArray[Int32]
  cdef_map : FixedArray[Int32]
  skip_map : FixedArray[Int32]
  lf_v_map : FixedArray[Int32]
  lf_h_map : FixedArray[Int32]
  lf_u_map : FixedArray[Int32]
  lf_w_map : FixedArray[Int32]
  mut last_qidx : Int32
  last_delta_lf : FixedArray[Int32]
  lf : FixedArray[Int32]
  mut skip : Bool
  mut y_mode : Int32
  mut y_angle : Int32
  mut uv_mode : Int32
  mut uv_angle : Int32
  mut tx : Int32
  mut uvtx : Int32
  mut cfl_alpha : FixedArray[Int32]
  mut seg_pred : Int32
  mut pal_sz_y : Int32
  mut pal_sz_uv : Int32
  mut cdef_idx : FixedArray[Int32]
  mut cdef_at : Int32
}

///|
fn Tile::new(
  data : BytesView,
  fb : FrameBuffer,
  seq : Sequence,
  frame : Frame,
  cdf : FixedArray[Int32],
  allow_update : Bool,
) -> Tile {
  let bw = (fb.width + 3) >> 2
  let bh = (fb.height + 3) >> 2
  let across = ((bw + 31) >> 5) + 1
  let above : Array[Ctx] = []
  for _ in 0..<across {
    above.push(Ctx::new())
  }
  let uv_bw = ((bw + fb.ss_hor) >> fb.ss_hor) + 1
  let uv_bh = ((bh + fb.ss_ver) >> fb.ss_ver) + 1
  {
    msac: Msac::new(data, allow_update~),
    cdf,
    fb,
    seq,
    frame,
    bw,
    bh,
    bx: 0,
    by: 0,
    above,
    left: Ctx::new(),
    decoded_y: FixedArray::make(bw * bh + 64, 0),
    decoded_uv: FixedArray::make(uv_bw * uv_bh + 64, 0),
    cf: FixedArray::make(1024, 0),
    levels: FixedArray::make(32 * 34, 0),
    edges: FixedArray::make(2 * edge_corner + 8, b'\x00'),
    block: FixedArray::make(64 * 64, b'\x00'),
    ac: FixedArray::make(32 * 32, 0),
    dq: quantiser(seq, frame),
    txw_map: FixedArray::make(bw * bh + 64, 0),
    txh_map: FixedArray::make(bw * bh + 64, 0),
    uv_txw_map: FixedArray::make(uv_bw * uv_bh + 64, 0),
    uv_txh_map: FixedArray::make(uv_bw * uv_bh + 64, 0),
    cdef_map: FixedArray::make(bw * bh + 64, 0),
    skip_map: FixedArray::make(bw * bh + 64, 1),
    lf_v_map: FixedArray::make(bw * bh + 64, 0),
    lf_h_map: FixedArray::make(bw * bh + 64, 0),
    lf_u_map: FixedArray::make(bw * bh + 64, 0),
    lf_w_map: FixedArray::make(bw * bh + 64, 0),
    last_qidx: frame.yac,
    last_delta_lf: FixedArray::make(4, 0),
    lf: FixedArray::from_array([
      frame.lf_y0,
      frame.lf_y1,
      frame.lf_u,
      frame.lf_v,
    ]),
    skip: false,
    y_mode: 0,
    y_angle: 0,
    uv_mode: 0,
    uv_angle: 0,
    tx: 0,
    uvtx: 0,
    cfl_alpha: FixedArray::make(2, 0),
    seg_pred: 0,
    pal_sz_y: 0,
    pal_sz_uv: 0,
    cdef_idx: FixedArray::make(4, -1),
    cdef_at: 0,
  }
}

///|
/// The quantiser's two values for each plane, at the frame's quantiser index.
fn quantiser(seq : Sequence, frame : Frame) -> FixedArray[Int32] {
  quantiser_at(seq, frame, frame.yac)
}

///|
/// The same at one superblock's index, which a frame with deltas may move.
fn quantiser_at(
  seq : Sequence,
  frame : Frame,
  index : Int32,
) -> FixedArray[Int32] {
  let hbd = if seq.hbd != 0 { 1 } else { 0 }
  let yac = index
  let ydc = clip_q(yac + frame.ydc_delta)
  let udc = clip_q(yac + frame.udc_delta)
  let uac = clip_q(yac + frame.uac_delta)
  let vdc = clip_q(yac + frame.vdc_delta)
  let vac = clip_q(yac + frame.vac_delta)
  let base = hbd * 512
  FixedArray::from_array([
    dq_tbl[base + ydc * 2],
    dq_tbl[base + yac * 2 + 1],
    dq_tbl[base + udc * 2],
    dq_tbl[base + uac * 2 + 1],
    dq_tbl[base + vdc * 2],
    dq_tbl[base + vac * 2 + 1],
  ])
}

///|
/// One filter level: the frame's, moved by a superblock's delta and then by the
/// reference delta the frame carries for the picture it is coding.
///
/// An intra picture is reference zero, whose delta starts at one — so an intra
/// frame filters one step harder than its header says unless the frame uses the
/// bit it has to say otherwise.
fn filter_level(frame : Frame, base : Int32, delta : Int32) -> Int32 {
  let mut value = base + delta
  if value < 0 {
    value = 0
  } else if value > 63 {
    value = 63
  }
  if frame.mode_ref_delta_enabled {
    value = value + (frame.ref_delta[0] << (if value >= 32 { 1 } else { 0 }))
    if value < 0 {
      value = 0
    } else if value > 63 {
      value = 63
    }
  }
  value
}

///|
fn clip_q(value : Int32) -> Int32 {
  if value < 0 {
    0
  } else if value > 255 {
    255
  } else {
    value
  }
}

///|
/// Where the matrix of a plane's transform begins, or -1 when the frame does
/// not weight it.
fn qm_offset(frame : Frame, plane : Int32, tx : Int32) -> Int32 {
  let level = if plane == 0 {
    frame.qm_y
  } else if plane == 1 {
    frame.qm_u
  } else {
    frame.qm_v
  }
  if level == 0 {
    return -1
  }
  let variant = if plane == 0 { 0 } else { 1 }
  qm_index[(level * 2 + variant) * 19 + tx]
}

///|
/// The symbol of one syntax element, from the row its context names.
fn sym(t : Tile, element : Int32, context : Int32, n : Int32) -> Int32 {
  let at = cdf_row(t.cdf, element, context)
  if at < 0 || at + n >= t.cdf.length() || context < 0 {
    abort("cdf row out of range: element \{element} context \{context}")
  }
  t.msac.symbol(t.cdf, at, n)
}

///|
fn bit_sym(t : Tile, element : Int32, context : Int32) -> Int32 {
  t.msac.bool_adapt(t.cdf, cdf_row(t.cdf, element, context))
}

///|
/// The neighbour state above the column the block starts at.
fn above_of(t : Tile, bx : Int32) -> Ctx {
  t.above[bx >> 5]
}

///|
fn min_i32(a : Int32, b : Int32) -> Int32 {
  if a < b {
    a
  } else {
    b
  }
}

///|
fn max_i32(a : Int32, b : Int32) -> Int32 {
  if a > b {
    a
  } else {
    b
  }
}

///|
/// Whether the given four-pixel square of a plane has been reconstructed.
fn marked(
  bitmap : FixedArray[Int32],
  across : Int32,
  x : Int32,
  y : Int32,
) -> Bool {
  if x < 0 || y < 0 || x >= across {
    return false
  }
  let at = y * across + x
  if at < 0 || at >= bitmap.length() {
    return false
  }
  bitmap[at] != 0
}
