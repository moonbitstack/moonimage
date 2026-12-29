// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Writing a picture as frequencies.
//
// The reader of the two DWA compressions is in `dwa.mbt`; this is the half that
// turns a chunk into one. A block of eight by eight samples of a channel that
// carries light is put on the curve a display has, converted to a luminance and
// two differences when it travels with the other two channels of a colour,
// transformed, and quantized until every coefficient sits on the coarsest grid
// the level allows. What is left over — alpha, a mask, a depth — is run-length
// coded, because a transform would change what those channels mean.
//
// The tolerance is not written in the file: a reader only has to know what the
// coefficients are, not how finely they were rounded. That is what makes the
// quantizer this writer's own business, and it is why the numbers below can be
// the largest grid within the tolerance rather than the smallest set of bits,
// which is what the format's own writer looks for.

///|
/// The level the two compressions are written at. Forty-five is the value the
/// format's own writer uses: the tolerance of a coefficient is this number over
/// a hundred thousand, times the weight of its frequency.
const DWA_LEVEL : Double = 45.0

///|
/// The quality a chunk is written at, as the tables the quantizer needs: the
/// curve from linear light to the domain a coefficient lives in, and how coarse
/// a grid each of the sixty-four coefficients may be rounded to.
priv struct DwaCurve {
  /// The curve, over every half: what a sample looks like before it is
  /// transformed.
  nonlinear : FixedArray[Int32]
  /// Half the width of the grid a luminance coefficient is rounded to.
  luma : FixedArray[Float]
  /// The same for the two differences of a colour, which the eye is less
  /// sensitive to and which may therefore be rounded more.
  chroma : FixedArray[Float]
}

///|
/// The weights of the luminance quantizer: how much error each frequency may
/// carry, in the order a block reads its coefficients. They are the table a
/// JPEG encoder uses, which is a statement about eyes rather than about this
/// format.
fn dwa_luma_weights() -> FixedArray[Int32] {
  [
    16, 11, 10, 16, 24, 40, 51, 61, 12, 12, 14, 19, 26, 58, 60, 55, 14, 13, 16, 24,
    40, 57, 69, 56, 14, 17, 22, 29, 51, 87, 80, 62, 18, 22, 37, 56, 68, 109, 103,
    77, 24, 35, 55, 64, 81, 104, 113, 92, 49, 64, 78, 87, 103, 121, 120, 101, 72,
    92, 95, 98, 112, 100, 103, 99,
  ]
}

///|
/// The weights of the two differences of a colour, which are coarser: the eye
/// resolves a change of hue less finely than a change of brightness.
fn dwa_chroma_weights() -> FixedArray[Int32] {
  [
    17, 18, 24, 47, 99, 99, 99, 99, 18, 21, 26, 66, 99, 99, 99, 99, 24, 26, 56, 99,
    99, 99, 99, 99, 47, 66, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99,
  ]
}

///|
/// The largest power of two that is not above a tolerance: the grid a
/// coefficient is rounded to is twice this, so that rounding never moves it
/// further than the tolerance allows.
fn dwa_step(tolerance : Float) -> Float {
  if tolerance <= 0.0F {
    return 0.0F
  }
  let mut step = 1.0F
  while step > tolerance {
    step = step * 0.5F
  }
  step
}

///|
/// The grid of each of the sixty-four frequencies, from a table of weights.
///
/// A weight is divided by the smallest weight of its table, which is how the
/// format's own writer reads the same table: the quotient says how much more
/// error a frequency can carry than the one the table is scaled against.
fn dwa_grids(
  weights : FixedArray[Int32],
  smallest : Int32,
) -> FixedArray[Float] {
  let base = DWA_LEVEL / 100000.0
  let out : FixedArray[Float] = FixedArray::make(64, 0.0F)
  for i in 0..<64 {
    let tolerance = base * weights[i].to_double() / smallest.to_double()
    out[i] = dwa_step(Float::from_double(tolerance))
  }
  out
}

///|
/// The curve from linear light to the domain a coefficient lives in.
///
/// Up to one it is the two-and-a-fifth root, which is what a display does; above
/// one, where a root would leave the range, it is the logarithm of the same
/// base, which keeps a picture of a light source from clipping. It is the
/// inverse of the curve the reader applies, and both are built from the same two
/// formulas.
fn dwa_nonlinear_step(bits : Int32) -> Int32 {
  if bits == 0 || (bits & 0x7C00) == 0x7C00 {
    return 0
  }
  let value = @raster.half_to_float(bits).to_double()
  let sign = if value < 0.0 { -1.0 } else { 1.0 }
  let magnitude = if value < 0.0 { -value } else { value }
  let mapped = if magnitude <= 1.0 {
    @math.pow(magnitude, 1.0 / 2.2)
  } else {
    @math.ln(magnitude) / 2.2 + 1.0
  }
  @raster.float_to_half(Float::from_double(sign * mapped))
}

///|
/// The tables a chunk is written with, built once for a file rather than once
/// for each of its chunks: the curve is sixty-five thousand entries, and half of
/// them are exponentials.
fn dwa_curve() -> DwaCurve {
  let nonlinear : FixedArray[Int32] = FixedArray::make(65536, 0)
  for bits in 0..<65536 {
    nonlinear[bits] = dwa_nonlinear_step(bits)
  }
  {
    nonlinear,
    luma: dwa_grids(dwa_luma_weights(), 10),
    chroma: dwa_grids(dwa_chroma_weights(), 17),
  }
}

///|
/// The rules a chunk is written with: what happens to a channel whose suffix is
/// one of the names the format knows, and which of a colour triplet it is.
///
/// They are the rules the reader of the format assumes when a block is older
/// than the second version, written down so that a later version can add to
/// them.
fn dwa_default_rules() -> Array[DwaRule] {
  let rules : Array[DwaRule] = []
  for (suffix, colour) in [("R", 0), ("G", 1), ("B", 2)] {
    for kind in [1, 2] {
      rules.push({
        suffix,
        scheme: DWA_TRANSFORMED,
        colour,
        insensitive: false,
        kind,
      })
    }
  }
  for suffix in ["Y", "BY", "RY"] {
    for kind in [1, 2] {
      rules.push({
        suffix,
        scheme: DWA_TRANSFORMED,
        colour: -1,
        insensitive: false,
        kind,
      })
    }
  }
  for kind in [0, 1, 2] {
    rules.push({
      suffix: "A",
      scheme: DWA_RUNS,
      colour: -1,
      insensitive: false,
      kind,
    })
  }
  rules
}

///|
/// The suffix of a channel name: what follows its last dot, which is the part a
/// rule is matched against.
fn dwa_suffix_of(name : String) -> String {
  let dot = dwa_last_dot(name)
  if dot < 0 {
    name
  } else {
    name[dot + 1:].to_owned()
  }
}

///|
/// A chunk of DWA blocks, as the bytes the file holds.
fn dwa_pack(
  raw : Bytes,
  channels : Array[Channel],
  width : Int32,
  lines : Int32,
  curve : DwaCurve,
) -> Bytes {
  let rules = dwa_default_rules()
  let (order, groups) = dwa_classify(channels, rules, width)
  let row_size = dwa_row_size(channels, width)
  // Where each channel's samples start within a scanline, which the rules do not
  // say and the order the channels are written in does.
  let bases : FixedArray[Int32] = FixedArray::make(channels.length(), 0)
  for channel in order {
    bases[channel.index] = channel.base
  }
  let blocks_across = (width + 7) / 8
  let blocks_down = (lines + 7) / 8
  let blocks_total = blocks_across * blocks_down
  let ac : Array[Int32] = []
  let dc : Array[Int32] = []
  let unknown = @wire.Writer::new()
  let runs = @wire.Writer::new()
  let mut unknown_raw = 0
  let mut runs_raw = 0
  let taken : FixedArray[Bool] = FixedArray::make(channels.length(), false)
  // The three channels of a colour are transformed together, and their
  // coefficients come before the ones of a channel that stands alone.
  for group in groups {
    dwa_encode_unit(
      raw,
      row_size,
      width,
      lines,
      [group[0], group[1], group[2]],
      channels,
      bases,
      curve,
      blocks_across,
      blocks_down,
      blocks_total,
      ac,
      dc,
    )
    for i in 0..<3 {
      taken[group[i]] = true
    }
  }
  for channel in order {
    match channel.scheme {
      DWA_TRANSFORMED =>
        if !taken[channel.index] {
          dwa_encode_unit(
            raw,
            row_size,
            width,
            lines,
            [channel.index],
            channels,
            bases,
            curve,
            blocks_across,
            blocks_down,
            blocks_total,
            ac,
            dc,
          )
          taken[channel.index] = true
        }
      DWA_RUNS => {
        // The bytes of a sample are split by significance: every first byte of
        // a run of pixels, then every second. A run of neighbouring samples
        // shares its high bytes far more often than its low ones, which is what
        // makes the split worth doing.
        let base = channel.base
        for byte in 0..<channel.sample {
          for line in 0..<lines {
            for x in 0..<width {
              let at = line * row_size + base + x * channel.sample + byte
              runs.u8(raw[at].to_int())
              runs_raw = runs_raw + 1
            }
          }
        }
      }
      _ => {
        let base = channel.base
        for line in 0..<lines {
          for x in 0..<width {
            for byte in 0..<channel.sample {
              let at = line * row_size + base + x * channel.sample + byte
              unknown.u8(raw[at].to_int())
              unknown_raw = unknown_raw + 1
            }
          }
        }
      }
    }
  }
  let unknown_bytes = unknown.to_bytes()
  let runs_bytes = runs.to_bytes()
  let ac_bytes = dwa_words_out(ac)
  let dc_bytes = dwa_words_out(dc)
  let unknown_packed = if unknown_raw > 0 {
    @zlib.zlib(unknown_bytes, level=9)
  } else {
    b""
  }
  let ac_packed = if ac.length() > 0 {
    @zlib.zlib(ac_bytes, level=9)
  } else {
    b""
  }
  let dc_packed = if dc.length() > 0 {
    @zlib.zlib(dwa_deconstruct(dc_bytes), level=9)
  } else {
    b""
  }
  let rle = if runs_raw > 0 { dwa_runs_pack(runs_bytes[:]) } else { b"" }
  let runs_packed = if runs_raw > 0 { @zlib.zlib(rle, level=9) } else { b"" }
  let runs_unpacked = rle.length()
  let rule_table = dwa_rules_out(rules, channels)
  let writer = @wire.Writer::new()
  dwa_u64(writer, 2)
  dwa_u64(writer, unknown_raw)
  dwa_u64(writer, unknown_packed.length())
  dwa_u64(writer, ac_packed.length())
  dwa_u64(writer, dc_packed.length())
  dwa_u64(writer, runs_packed.length())
  dwa_u64(writer, runs_unpacked)
  dwa_u64(writer, runs_raw)
  dwa_u64(writer, ac.length())
  dwa_u64(writer, dc.length())
  // Deflate, which every reader of the second version can undo; the older
  // Huffman code of the same coefficients is a thing this writer does not need.
  dwa_u64(writer, DWA_DEFLATE)
  // The length of the table counts itself, which is how a reader knows where the
  // first stream begins.
  writer.u16_le(rule_table.length() + 2)
  writer.bytes(rule_table)
  writer.bytes(unknown_packed)
  writer.bytes(ac_packed)
  writer.bytes(dc_packed)
  writer.bytes(runs_packed)
  writer.to_bytes()
}
