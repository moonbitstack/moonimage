// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// The coefficients of one channel, or of three that share a colour, as blocks.
///
/// The averages go to their own stream, one plane per channel and then one
/// block after another; the coefficients above them go to a second stream, one
/// block at a time with the channels of a colour inside a block.
fn dwa_encode_unit(
  raw : Bytes,
  row_size : Int32,
  width : Int32,
  lines : Int32,
  members : Array[Int32],
  channels : Array[Channel],
  bases : FixedArray[Int32],
  curve : DwaCurve,
  blocks_across : Int32,
  blocks_down : Int32,
  blocks_total : Int32,
  ac : Array[Int32],
  dc : Array[Int32],
) -> Unit {
  let components = members.length()
  let unit_dc : FixedArray[Int32] = FixedArray::make(
    blocks_total * components,
    0,
  )
  let block : Array[FixedArray[Float]] = []
  for _ in 0..<components {
    block.push(FixedArray::make(64, 0.0F))
  }
  let zig = dwa_zigzag_order()
  for by in 0..<blocks_down {
    for bx in 0..<blocks_across {
      for component in 0..<components {
        let channel = channels[members[component]]
        let values = block[component]
        for y in 0..<8 {
          let mut vy = by * 8 + y
          if vy >= lines {
            vy = lines - (vy - (lines - 1))
          }
          if vy < 0 {
            vy = lines - 1
          }
          for x in 0..<8 {
            let mut vx = bx * 8 + x
            if vx >= width {
              vx = width - (vx - (width - 1))
            }
            if vx < 0 {
              vx = width - 1
            }
            let bits = dwa_sample(
              raw,
              row_size,
              bases[members[component]],
              channel,
              vy,
              vx,
            )
            // A colour is always put on the curve: the three are converted to a
            // luminance and two differences, and a difference of two curved
            // values is not the curve of a difference.
            let mapped = if components == 3 || !channel.linear {
              curve.nonlinear[bits]
            } else {
              bits
            }
            values[y * 8 + x] = @raster.half_to_float(mapped)
          }
        }
      }
      if components == 3 {
        dwa_forward_colour(block[0], block[1], block[2])
      }
      for component in 0..<components {
        dwa_transform(block[component])
        let index = by * blocks_across + bx
        let zigzag : FixedArray[Int32] = FixedArray::make(64, 0)
        let grids = if component == 0 { curve.luma } else { curve.chroma }
        for i in 0..<64 {
          zigzag[zig[i]] = dwa_quantize(block[component][i], grids[i])
        }
        unit_dc[component * blocks_total + index] = zigzag[0]
        dwa_runs_of_block(zigzag, ac)
      }
    }
  }
  for value in unit_dc {
    dc.push(value)
  }
}

///|
/// One sample of a channel of the chunk, as half-float bits.
fn dwa_sample(
  raw : Bytes,
  row_size : Int32,
  base : Int32,
  channel : Channel,
  line : Int32,
  x : Int32,
) -> Int32 {
  let at = line * row_size + base + x * channel.sample
  if channel.sample == 2 {
    raw[at].to_int() | (raw[at + 1].to_int() << 8)
  } else {
    // A float goes through the transform as a half, clamped to the range a half
    // can hold rather than turned into an infinity the quantizer would read as
    // damage.
    let value = @raster.float_at(raw, at)
    let clamped = if value > 65504.0F {
      65504.0F
    } else if value < -65504.0F {
      -65504.0F
    } else {
      value
    }
    @raster.float_to_half(clamped)
  }
}

///|
/// The luminance and the two differences a colour travels as.
///
/// The first channel keeps the luminance, the second the difference of blue from
/// it, the third the difference of red: that is the order the reader puts them
/// back in.
fn dwa_forward_colour(
  first : FixedArray[Float],
  second : FixedArray[Float],
  third : FixedArray[Float],
) -> Unit {
  for i in 0..<64 {
    let red = first[i]
    let green = second[i]
    let blue = third[i]
    first[i] = 0.2126F * red + 0.7152F * green + 0.0722F * blue
    second[i] = -0.1146F * red - 0.3854F * green + 0.5F * blue
    third[i] = 0.5F * red - 0.4542F * green - 0.0458F * blue
  }
}

///|
/// The forward cosine transform of a block, in place: the rows first, then the
/// columns, which is what makes it separable.
///
/// The arithmetic is the one the inverse undoes, with the same constants in the
/// same order. The constants are half the cosines the format's portable path
/// computes; its vectorized path carries values that differ in their last bit,
/// so the two were never the same transform to begin with.
fn dwa_transform(data : FixedArray[Float]) -> Unit {
  for row in 0..<8 {
    dwa_transform_line(data, row * 8, 1)
  }
  for column in 0..<8 {
    dwa_transform_line(data, column, 8)
  }
}

///|
/// One pass of the transform: eight values a stride apart, replaced by their
/// eight frequencies.
fn dwa_transform_line(
  data : FixedArray[Float],
  base : Int32,
  stride : Int32,
) -> Unit {
  let at = fn(i : Int32) -> Int32 { base + i * stride }
  let a0 = data[at(0)] + data[at(7)]
  let a1 = data[at(1)] + data[at(2)]
  let a2 = data[at(1)] - data[at(2)]
  let a3 = data[at(3)] + data[at(4)]
  let a4 = data[at(3)] - data[at(4)]
  let a5 = data[at(5)] + data[at(6)]
  let a6 = data[at(5)] - data[at(6)]
  let a7 = data[at(0)] - data[at(7)]
  let mut k0 = DWA_QUARTER * (a0 + a3)
  let mut k1 = DWA_QUARTER * (a1 + a5)
  let even0 = 0.5F * (k0 + k1)
  let even4 = 0.5F * (k0 - k1)
  let mut rot_x = a2 - a6
  let mut rot_y = a0 - a3
  let even2 = DWA_F * rot_x + DWA_C * rot_y
  let even6 = DWA_F * rot_y - DWA_C * rot_x
  k0 = DWA_QUARTER * (a1 - a5)
  k1 = -DWA_QUARTER * (a2 + a6)
  rot_x = a7 - k0
  rot_y = a4 + k1
  let odd3 = DWA_D * rot_x - DWA_E * rot_y
  let odd5 = DWA_E * rot_x + DWA_D * rot_y
  rot_x = a7 + k0
  rot_y = k1 - a4
  let odd1 = DWA_B * rot_x - DWA_G * rot_y
  let odd7 = DWA_G * rot_x + DWA_B * rot_y
  data[at(0)] = even0
  data[at(1)] = odd1
  data[at(2)] = even2
  data[at(3)] = odd3
  data[at(4)] = even4
  data[at(5)] = odd5
  data[at(6)] = even6
  data[at(7)] = odd7
}

///|
/// Half the cosine of a quarter turn, unhalved: the constant the transform
/// multiplies the sums by before taking half of them.
const DWA_QUARTER : Float = 0.70710678F

///|
/// A coefficient rounded to the coarsest half-float grid within the tolerance of
/// its frequency.
///
/// A grid twice the step means rounding moves the coefficient by at most one
/// step, and the step never exceeds the tolerance. A coefficient smaller than
/// the step becomes nought, which is what a run of noughts in the stream is made
/// of.
fn dwa_quantize(value : Float, step : Float) -> Int32 {
  let bits = @raster.float_to_half(value)
  if step <= 0.0F || (bits & 0x7C00) == 0x7C00 {
    return bits
  }
  let span = step * 2.0F
  let scaled = value / span
  let rounded = if scaled < 0.0F {
    Float::from_double(-(-scaled + 0.5F).to_int().to_double())
  } else {
    Float::from_double((scaled + 0.5F).to_int().to_double())
  }
  @raster.float_to_half(rounded * span)
}

///|
/// The coefficients above the first of a block, with a run of noughts written as
/// one word: the high byte of the word is two hundred and fifty-five, and the
/// low byte is how many noughts there are. The word that means a run of noughts
/// to the end of the block is written as itself, which is how a reader tells it
/// from a run of two hundred and fifty-five.
fn dwa_runs_of_block(zigzag : FixedArray[Int32], ac : Array[Int32]) -> Unit {
  let mut at = 1
  while at < 64 {
    if zigzag[at] != 0 {
      ac.push(zigzag[at])
      at = at + 1
      continue
    }
    let mut run = 1
    while at + run < 64 && zigzag[at + run] == 0 {
      run = run + 1
    }
    if run == 1 {
      ac.push(0)
    } else if at + run == 64 {
      ac.push(0xFF00)
    } else {
      ac.push(0xFF00 | run)
    }
    at = at + run
  }
}

///|
/// The coefficients as the little-endian words the streams hold.
fn dwa_words_out(words : Array[Int32]) -> Bytes {
  let out : FixedArray[Byte] = FixedArray::make(words.length() * 2, b'\x00')
  for i in 0..<words.length() {
    out[i * 2] = (words[i] & 0xFF).to_byte()
    out[i * 2 + 1] = ((words[i] >> 8) & 0xFF).to_byte()
  }
  Bytes::from_array(out.clamped_view())
}

///|
/// The rule table at the head of the block: a length, then one rule for each
/// suffix that describes a channel of this chunk, in the order the default rules
/// carry them.
///
/// A rule is a name, a nought, a byte that says which of a colour triplet the
/// channel is and how it is compressed, and the type of its samples.
fn dwa_rules_out(rules : Array[DwaRule], channels : Array[Channel]) -> Bytes {
  let body = @wire.Writer::new()
  for rule in rules {
    let mut used = false
    for channel in channels {
      if dwa_rule_matches(rule, dwa_suffix_of(channel.name), channel.kind) {
        used = true
      }
    }
    if !used {
      continue
    }
    body.bytes(@utf8.encode(rule.suffix))
    body.u8(0)
    let tag = ((rule.colour + 1) << 4) |
      (rule.scheme << 2) |
      (if rule.insensitive { 1 } else { 0 })
    body.u8(tag)
    body.u8(rule.kind)
  }
  body.to_bytes()
}

///|
/// The run-length code of the alpha of a chunk, in the shape the reader's
/// expander undoes: a count of nought to one hundred and twenty-seven is that
/// many repeats of the byte after it, and a count of one hundred and twenty-eight
/// to two hundred and fifty-five is a literal run of the bytes after it, of the
/// length the count lacks to two hundred and fifty-six.
fn dwa_runs_pack(data : BytesView) -> Bytes {
  let out = @wire.Writer::new()
  let end = data.length()
  let mut at = 0
  while at < end {
    let mut run = 1
    while at + run < end && data[at + run] == data[at] && run < 128 {
      run = run + 1
    }
    if run >= 3 {
      out.u8(run - 1)
      out.u8(data[at].to_int())
      at = at + run
      continue
    }
    // A literal run: the bytes up to the next three of a kind, and no longer
    // than the count can say.
    let mut take = 0
    let mut cursor = at
    while cursor < end && take < 127 {
      let mut ahead = 1
      while cursor + ahead < end &&
            data[cursor + ahead] == data[cursor] &&
            ahead < 3 {
        ahead = ahead + 1
      }
      if ahead >= 3 {
        break
      }
      cursor = cursor + 1
      take = take + 1
    }
    if take == 0 {
      take = 1
      cursor = at + 1
    }
    out.u8(256 - take)
    for i in 0..<take {
      out.u8(data[at + i].to_int())
    }
    at = at + take
  }
  out.to_bytes()
}
