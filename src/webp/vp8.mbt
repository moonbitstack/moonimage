// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// VP8, the lossy codec inside a WebP.
//
// https://datatracker.ietf.org/doc/html/rfc6386
//
// VP8 is the intra frame of a video codec, so the picture is built out of
// prediction and residue rather than transmitted whole:
//
//   * a boolean arithmetic coder that narrows an interval rather than packing
//     bits, one decision at a time, each at its own probability;
//   * ten predictors for four-by-four blocks and four for sixteen-by-sixteen
//     ones, all of which copy or average the row above and the column to the
//     left — which is why the picture is rebuilt from the top left and cannot
//     be decoded in parallel by block;
//   * a residual coded as quantised transform coefficients, in a run-length
//     code that says "no more", "zero", "one" or "large", with five probability
//     contexts per frequency band;
//   * a loop filter along every macroblock and transform edge, which is what
//     keeps the blockiness out of the visible picture; it runs after the whole
//     frame is reconstructed, because prediction uses unfiltered samples.
//
// Samples are held on planes of whole macroblocks — sixteen by sixteen, with
// one row and one column of border — because prediction reads one sample above
// and one to the left, and the last macroblock is rarely the last row of the
// picture. Colour is 4:2:0: luma at full size, two chroma planes at half, and
// the conversion back to RGB interpolates chroma between the two rows it sits
// between, which is what the reference decoder does and what a browser shows.

// ---------------------------------------------------------------------------
// The arithmetic coder

///|
/// The boolean decoder: a range that narrows with every bit, and a window of
/// input bits held in `value`.
///
/// Every decision in VP8 goes through `bit`, so this is where a stream either
/// stays in step or does not. The invariant that keeps it exact is
/// `value < range << 8`: a zero keeps the left part of the interval and a one
/// takes the right, and the range is renormalised back above 128 each time.
priv struct Coder {
  data : BytesView
  end : Int32
  mut at : Int32
  mut range : Int32
  mut value : Int32
  mut count : Int32
}

///|
/// A decoder over `data[at..<end]`, primed with the first two bytes.
fn Coder::new(data : BytesView, at : Int32, end : Int32) -> Coder {
  let mut value = 0
  let mut cursor = at
  if cursor < end {
    value = data[cursor].to_int()
    cursor = cursor + 1
  }
  value = value << 8
  if cursor < end {
    value = value | data[cursor].to_int()
    cursor = cursor + 1
  }
  { data, end, at: cursor, range: 255, value, count: 0, }
}

///|
/// One bit, coded at a `prob/256` probability of being zero.
///
/// Past the end of the partition the input reads as zero and decoding carries
/// on. That is not a concession: the coder holds a window of bits rather than
/// consuming them, so a frame read to its last macroblock always asks for a
/// byte or two that the encoder had no reason to write.
fn Coder::bit(self : Coder, prob : Int32) -> Int32 {
  let split = 1 + (((self.range - 1) * prob) >> 8)
  let big = split << 8
  let mut answer = 0
  if self.value >= big {
    answer = 1
    self.range = self.range - split
    self.value = self.value - big
  } else {
    self.range = split
  }
  while self.range < 128 {
    self.value = self.value << 1
    self.range = self.range << 1
    let count = self.count + 1
    if count == 8 {
      self.count = 0
      if self.at < self.end {
        self.value = self.value | self.data[self.at].to_int()
        self.at = self.at + 1
      }
    } else {
      self.count = count
    }
  }
  answer
}

///|
/// One bit at even odds.
fn Coder::flag(self : Coder) -> Int32 {
  self.bit(128)
}

///|
/// An unsigned literal of `bits` bits, most significant first.
fn Coder::literal(self : Coder, bits : Int32) -> Int32 {
  let mut value = 0
  for _ in 0..<bits {
    value = (value << 1) | self.flag()
  }
  value
}

///|
/// A literal that a trailing flag can turn negative: `bits` of magnitude, then
/// the sign.
fn Coder::signed_literal(self : Coder, bits : Int32) -> Int32 {
  let magnitude = self.literal(bits)
  if self.flag() == 1 {
    -magnitude
  } else {
    magnitude
  }
}

// ---------------------------------------------------------------------------
// The frame header

///|
/// Everything the frame header says, which is everything the frame needs: how
/// big it is, how hard it was quantised, how strongly its edges are filtered,
/// and the probabilities its coefficients are coded at.
priv struct Frame {
  mb_w : Int32
  mb_h : Int32
  // Segmentation: four quadrants with their own quantiser and filter strength.
  mut use_segment : Bool
  mut update_map : Bool
  mut absolute_delta : Bool
  segment_quant : FixedArray[Int32]
  segment_filter : FixedArray[Int32]
  segment_probs : FixedArray[Int32]
  // The loop filter.
  mut filter_simple : Bool
  mut filter_level : Int32
  mut sharpness : Int32
  mut use_lf_delta : Bool
  ref_lf_delta : FixedArray[Int32]
  mode_lf_delta : FixedArray[Int32]
  mut filter_type : Int32
  // Quantiser steps per segment: luma DC and AC, the second-order luma block
  // that holds sixteen DCs, and chroma.
  y1dc : FixedArray[Int32]
  y1ac : FixedArray[Int32]
  y2dc : FixedArray[Int32]
  y2ac : FixedArray[Int32]
  uvdc : FixedArray[Int32]
  uvac : FixedArray[Int32]
  // [block type][band][context][token], flattened.
  probs : FixedArray[Int32]
  mut use_skip : Bool
  mut skip_prob : Int32
}

///|
fn Frame::new(width : Int32, height : Int32) -> Frame {
  {
    mb_w: (width + 15) >> 4,
    mb_h: (height + 15) >> 4,
    use_segment: false,
    update_map: false,
    absolute_delta: true,
    segment_quant: FixedArray::make(4, 0),
    segment_filter: FixedArray::make(4, 0),
    segment_probs: FixedArray::make(3, 255),
    filter_simple: false,
    filter_level: 0,
    sharpness: 0,
    use_lf_delta: false,
    ref_lf_delta: FixedArray::make(4, 0),
    mode_lf_delta: FixedArray::make(4, 0),
    filter_type: 0,
    y1dc: FixedArray::make(4, 0),
    y1ac: FixedArray::make(4, 0),
    y2dc: FixedArray::make(4, 0),
    y2ac: FixedArray::make(4, 0),
    uvdc: FixedArray::make(4, 0),
    uvac: FixedArray::make(4, 0),
    probs: FixedArray::make(4 * 8 * 3 * 11, 128),
    use_skip: false,
    skip_prob: 0,
  }
}

///|
fn clamp(value : Int32, low : Int32, high : Int32) -> Int32 {
  if value < low {
    low
  } else if value > high {
    high
  } else {
    value
  }
}

///|
/// The segment header: whether quadrants carry their own quantiser and filter
/// strength, and the probabilities the map itself is coded at.
fn read_segment_header(coder : Coder, frame : Frame) -> Unit {
  frame.use_segment = coder.flag() == 1
  if frame.use_segment {
    frame.update_map = coder.flag() == 1
    if coder.flag() == 1 {
      frame.absolute_delta = coder.flag() == 1
      for s in 0..<4 {
        frame.segment_quant[s] = if coder.flag() == 1 {
          coder.signed_literal(7)
        } else {
          0
        }
      }
      for s in 0..<4 {
        frame.segment_filter[s] = if coder.flag() == 1 {
          coder.signed_literal(6)
        } else {
          0
        }
      }
    }
    if frame.update_map {
      for s in 0..<3 {
        frame.segment_probs[s] = if coder.flag() == 1 {
          coder.literal(8)
        } else {
          255
        }
      }
    }
  }
}

///|
/// The loop filter's header: how strong, how sharp, and whether the strength is
/// adjusted per reference frame and per block size.
fn read_filter_header(coder : Coder, frame : Frame) -> Unit {
  frame.filter_simple = coder.flag() == 1
  frame.filter_level = coder.literal(6)
  frame.sharpness = coder.literal(3)
  frame.use_lf_delta = coder.flag() == 1
  if frame.use_lf_delta {
    if coder.flag() == 1 {
      for i in 0..<4 {
        if coder.flag() == 1 {
          frame.ref_lf_delta[i] = coder.signed_literal(6)
        }
      }
      for i in 0..<4 {
        if coder.flag() == 1 {
          frame.mode_lf_delta[i] = coder.signed_literal(6)
        }
      }
    }
  }
  frame.filter_type = if frame.filter_level == 0 {
    0
  } else if frame.filter_simple {
    1
  } else {
    2
  }
}

///|
/// The six quantiser indices, and the steps they imply for all four segments.
///
/// The chroma DC step is indexed up to 117 rather than 127: the tail of that
/// table is for luminance, and a chroma block is a quarter of the area. The
/// second-order AC step is scaled by 155/100, computed as a multiply and a shift
/// so that it matches the reference to the bit.
fn read_quant(coder : Coder, frame : Frame) -> Unit {
  let base = coder.literal(7)
  let dy1dc = if coder.flag() == 1 { coder.signed_literal(4) } else { 0 }
  let dy2dc = if coder.flag() == 1 { coder.signed_literal(4) } else { 0 }
  let dy2ac = if coder.flag() == 1 { coder.signed_literal(4) } else { 0 }
  let duvdc = if coder.flag() == 1 { coder.signed_literal(4) } else { 0 }
  let duvac = if coder.flag() == 1 { coder.signed_literal(4) } else { 0 }
  for i in 0..<4 {
    let q = if !frame.use_segment {
      base
    } else if frame.absolute_delta {
      frame.segment_quant[i]
    } else {
      frame.segment_quant[i] + base
    }
    frame.y1dc[i] = dc_quant[clamp(q + dy1dc, 0, 127)]
    frame.y1ac[i] = ac_quant[clamp(q, 0, 127)]
    frame.y2dc[i] = dc_quant[clamp(q + dy2dc, 0, 127)] * 2
    let y2ac = (ac_quant[clamp(q + dy2ac, 0, 127)] * 101581) >> 16
    frame.y2ac[i] = if y2ac < 8 { 8 } else { y2ac }
    frame.uvdc[i] = dc_quant[clamp(q + duvdc, 0, 117)]
    frame.uvac[i] = ac_quant[clamp(q + duvac, 0, 127)]
  }
  if !frame.use_segment {
    for i in 1..<4 {
      frame.y1dc[i] = frame.y1dc[0]
      frame.y1ac[i] = frame.y1ac[0]
      frame.y2dc[i] = frame.y2dc[0]
      frame.y2ac[i] = frame.y2ac[0]
      frame.uvdc[i] = frame.uvdc[0]
      frame.uvac[i] = frame.uvac[0]
    }
  }
}

///|
/// The coefficient probabilities: whether the frame updates each of the
/// thousand defaults, then the skip flag's own probability.
fn read_coefficient_probs(coder : Coder, frame : Frame) -> Unit {
  for i in 0..<(4 * 8 * 3 * 11) {
    frame.probs[i] = if coder.bit(coeff_update[i]) == 1 {
      coder.literal(8)
    } else {
      default_coeff_probs[i]
    }
  }
  frame.use_skip = coder.flag() == 1
  if frame.use_skip {
    frame.skip_prob = coder.literal(8)
  }
}

// ---------------------------------------------------------------------------
// Intra prediction modes

///|
/// The band each coefficient belongs to. The first four get their own — DC, the
/// first AC, and the two either side of it — and everything past the sixth
/// shares the last, because their statistics differ little.
let bands : Array[Int32] = [0, 1, 2, 3, 6, 4, 5, 6, 6, 6, 6, 6, 6, 6, 6, 7, 0]

///|
/// The subblock mode tree as libwebp numbers it: a negative entry is a leaf
/// holding minus the mode, a positive one the node to descend to.
let mode_tree : Array[Int32] = [
  0, 1, -1, 2, -2, 3, 4, 6, -3, 5, -4, -5, -6, 7, -7, 8, -8, -9,
]
