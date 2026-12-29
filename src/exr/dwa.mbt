// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// DWA: a picture stored as the frequencies of its blocks.
//
// The compression an OpenEXR file uses when a photograph matters more than an
// exact pixel. A channel whose name says it is red, green, blue, luminance or a
// chroma difference is turned into frequencies by an eight-by-eight cosine
// transform, quantized, and coded; anything else — alpha, depth, a mask — is
// run-length coded or stored as it came, because the transform would change what
// those channels mean.
//
// Three questions have to be answered before any coefficient can be read, and
// the chunk answers all three itself: which channels go through the transform,
// which three of them go together as a colour, and how the scanlines of the
// chunk are split into blocks. Everything the reader needs is written at the
// head of the data block, so a reader of an older version can still read a file
// written by a newer one.
//
// The head is eleven counters, then one rule per channel suffix, then four
// streams: the coefficients above the first of each block, the first of each
// block, the run-length stream, and whatever was stored whole. The first two are
// entropy coded, the last two deflated.
//
// A block is eight by eight pixels, so the last block of a row or a column is
// partial. Its coefficients describe the whole eight by eight, and only the part
// inside the picture is kept.
//
// The transform is done in single precision, and the constants below are the
// ones the format's own portable path computes as half the cosine of an odd
// multiple of a sixteenth of a turn. Its vectorized path carries constants that
// differ in their last bit, so the two were never identical to begin with.
//
// https://openexr.com/en/latest/TechnicalIntroduction.html

///|
/// How many counters the head of a chunk holds.
const DWA_COUNTERS : Int32 = 11

///|
/// The counters, in the order the format writes them.
const DWA_VERSION : Int32 = 0

///|
const DWA_UNKNOWN_RAW : Int32 = 1

///|
const DWA_UNKNOWN_PACKED : Int32 = 2

///|
const DWA_AC_PACKED : Int32 = 3

///|
const DWA_DC_PACKED : Int32 = 4

///|
const DWA_RLE_PACKED : Int32 = 5

///|
const DWA_RLE_UNPACKED : Int32 = 6

///|
const DWA_RLE_RAW : Int32 = 7

///|
const DWA_AC_COUNT : Int32 = 8

///|
const DWA_DC_COUNT : Int32 = 9

///|
const DWA_AC_METHOD : Int32 = 10

///|
/// How a channel was compressed: stored whole, put through the transform, or
/// run-length coded.
const DWA_STORED : Int32 = 0

///|
const DWA_TRANSFORMED : Int32 = 1

///|
const DWA_RUNS : Int32 = 2

///|
/// How the coefficients above the first of each block were entropy coded.
const DWA_HUFFMAN : Int32 = 0

///|
const DWA_DEFLATE : Int32 = 1

///|
/// Half the cosine of a quarter turn.
const DWA_A : Float = 0.353553623F

///|
/// Half the cosine of a sixteenth of a turn.
const DWA_B : Float = 0.490392655F

///|
/// Half the cosine of an eighth of a turn.
const DWA_C : Float = 0.461939842F

///|
/// Half the cosine of three sixteenths of a turn.
const DWA_D : Float = 0.415734947F

///|
/// Half the cosine of five sixteenths of a turn.
const DWA_E : Float = 0.27778545F

///|
/// Half the cosine of three eighths of a turn.
const DWA_F : Float = 0.19134216F

///|
/// Half the cosine of seven sixteenths of a turn.
const DWA_G : Float = 0.0975457057F

///|
/// What the average of a block is worth, per axis.
const DWA_DC_SCALE : Float = 3.535536e-01F

///|
/// One rule from the head of the chunk: a channel name suffix, what happens to
/// such a channel, and which of a colour triplet it is.
priv struct DwaRule {
  suffix : String
  scheme : Int32
  /// Minus one for a channel that is not part of a colour, nought to two for
  /// one that is: red, green, blue.
  colour : Int32
  /// Whether the suffix is compared without case, which the first version of
  /// the format did: it matched `r` against `R`.
  insensitive : Bool
  /// What a sample of the channel is: nought for an unsigned integer, one for a
  /// half, two for a float.
  kind : Int32
}

///|
/// A channel of the chunk, with what the rules decided about it.
priv struct DwaChannel {
  /// Where the channel is in the file's channel list, which is the order the
  /// stand-alone streams are consumed in.
  index : Int32
  scheme : Int32
  /// The offset of the channel's first sample within a scanline, which comes
  /// after every channel before it in the file's list: a chunk is one channel
  /// after another, not one pixel after another.
  base : Int32
  sample : Int32
  /// Whether the samples are already perceptually uniform, in which case the
  /// curve is not applied to them.
  linear : Bool
}

///|
/// Where the next coefficient of each stream comes from.
priv struct DwaCursor {
  mut ac : Int32
  mut dc : Int32
}

///|
/// A chunk of DWA blocks, as the row-major bytes the rest of the reader wants.
fn dwa_unpack(
  body : BytesView,
  channels : Array[Channel],
  width : Int32,
  lines : Int32,
) -> Bytes raise @raster.Refused {
  let (counts, at, big) = dwa_head(body)
  let version = counts[DWA_VERSION]
  let rules = if version >= 2 {
    let size = dwa_word16(body, at, big)
    dwa_read_rules(body, at + 2, at + size)
  } else {
    dwa_legacy_rules()
  }
  let at = if version >= 2 { at + dwa_word16(body, at, big) } else { at }
  let packed = counts[DWA_UNKNOWN_PACKED] +
    counts[DWA_AC_PACKED] +
    counts[DWA_DC_PACKED] +
    counts[DWA_RLE_PACKED]
  if packed < 0 || at.to_int64() + packed.to_int64() > body.length().to_int64() {
    raise @raster.Truncated(at~, want=packed)
  }
  let window = body.clamped_view(start=at, end=body.length())
  let ac_at = counts[DWA_UNKNOWN_PACKED]
  let dc_at = ac_at + counts[DWA_AC_PACKED]
  let rle_at = dc_at + counts[DWA_DC_PACKED]
  let (order, groups) = dwa_classify(channels, rules, width)
  let row_size = dwa_row_size(channels, width)
  let plane_size = width * lines
  let planes : Array[FixedArray[Int32]] = []
  let decoded : Array[Bool] = []
  for _ in 0..<channels.length() {
    planes.push(FixedArray::make(0, 0))
    decoded.push(false)
  }
  let cursor : DwaCursor = { ac: 0, dc: 0, }
  let ac = dwa_ac_stream(window, counts, ac_at)
  let dc = dwa_dc_stream(window, counts, dc_at)
  let logs = dwa_curve_table(order)
  // A colour triplet is decoded with the curve; a channel on its own is decoded
  // with it unless the header calls the channel perceptually linear.
  for group in groups {
    let members : Array[Int32] = [group[0], group[1], group[2]]
    let flat : Array[FixedArray[Int32]] = []
    for _ in 0..<3 {
      flat.push(FixedArray::make(plane_size, 0))
    }
    dwa_decode_blocks(flat, width, lines, ac, dc, cursor, true, logs)
    for i in 0..<3 {
      planes[members[i]] = flat[i]
      decoded[members[i]] = true
    }
  }
  let out : FixedArray[Byte] = FixedArray::make(row_size * lines, b'\x00')
  let unknown = if counts[DWA_UNKNOWN_PACKED] > 0 {
    dwa_inflate(window, 0, counts[DWA_UNKNOWN_PACKED], counts[DWA_UNKNOWN_RAW])
  } else {
    b""
  }
  let runs = if counts[DWA_RLE_RAW] > 0 {
    let packed_runs = dwa_inflate(
      window,
      rle_at,
      counts[DWA_RLE_PACKED],
      counts[DWA_RLE_UNPACKED],
    )
    expand(packed_runs[:], counts[DWA_RLE_RAW]) catch {
      _ =>
        raise @raster.Unexpected(
          at=0,
          got="a run-length stream that does not decode",
          want="one that does",
        )
    }
  } else {
    b""
  }
  let mut unknown_offset = 0
  let mut runs_offset = 0
  for channel in order {
    match channel.scheme {
      DWA_TRANSFORMED => {
        if !decoded[channel.index] {
          let flat : Array[FixedArray[Int32]] = [
            FixedArray::make(plane_size, 0),
          ]
          dwa_decode_blocks(
            flat,
            width,
            lines,
            ac,
            dc,
            cursor,
            !channel.linear,
            logs,
          )
          planes[channel.index] = flat[0]
          decoded[channel.index] = true
        }
        dwa_write_plane(
          out,
          planes[channel.index],
          channel,
          width,
          lines,
          row_size,
        )
      }
      DWA_RUNS => {
        // The run-length stream holds a channel's bytes split by significance:
        // all of the first byte of every sample, then all of the second.
        let span = plane_size * channel.sample
        if runs_offset + span > runs.length() {
          raise @raster.Truncated(at=runs_offset, want=span)
        }
        for line in 0..<lines {
          let row = line * row_size + channel.base
          for x in 0..<width {
            for byte in 0..<channel.sample {
              out[row + x * channel.sample + byte] = runs[runs_offset +
                byte * plane_size +
                line * width +
                x]
            }
          }
        }
        runs_offset = runs_offset + span
      }
      _ => {
        let span = width * channel.sample
        if unknown_offset + span * lines > unknown.length() {
          raise @raster.Truncated(at=unknown_offset, want=span * lines)
        }
        for line in 0..<lines {
          let to = line * row_size + channel.base
          for i in 0..<span {
            out[to + i] = unknown[unknown_offset + line * span + i]
          }
        }
        unknown_offset = unknown_offset + span * lines
      }
    }
  }
  Bytes::from_array(out.clamped_view())
}

///|
/// The head of a chunk: eleven counters and where the rules begin.
///
/// The counters say how long each stream is, and the version of the block says
/// whether the rules follow them. They are a run of sixty-four-bit numbers that
/// the writer stores in the order its machine keeps them, which is what the
/// reference implementation does: on the machine this library is built for that
/// is little-endian, and a file from a big-endian writer has the same numbers
/// the other way round. Which of the two it is can be told from the numbers
/// themselves — a version above two, or streams longer than the chunk, are not
/// something a writer meant — so both are tried, smallest first.
fn dwa_head(
  body : BytesView,
) -> (FixedArray[Int32], Int32, Bool) raise @raster.Refused {
  let head = DWA_COUNTERS * 8
  if body.length() < head {
    raise @raster.Truncated(at=0, want=head)
  }
  match dwa_head_in(body, false) {
    Some(counts) => (counts, head, false)
    None =>
      match dwa_head_in(body, true) {
        Some(counts) => (counts, head, true)
        None =>
          raise @raster.Unexpected(
            at=0,
            got="a head whose streams do not fit the chunk",
            want="eleven counters a writer meant",
          )
      }
  }
}
