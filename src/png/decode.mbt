// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Reading PNG.
//
// The shape of the job: a header that says how wide, how deep and how the
// samples are arranged; a palette and a transparency key that change what a
// sample means; a deflate stream that has to be inflated to exactly the size the
// header predicted; a filter per row that has to be undone against the row above;
// and, if the image is interlaced, seven passes that each cover a different set
// of pixels.
//
// Every one of those is checked against the header rather than against the bytes
// that happen to be there, because the bytes are what a damaged file gets wrong.

///|
/// What IHDR says.
priv struct Header {
  width : Int32
  height : Int32
  depth : Int32
  color : Int32
  interlace : Bool
}

///|
/// How many samples a pixel has, given the colour type.
fn channels_of(color : Int32) -> Int32 {
  match color {
    0 => 1
    2 => 3
    3 => 1
    4 => 2
    _ => 4
  }
}

///|
/// The three bytes of each palette entry. Alpha is not here: a palette's alpha is
/// a separate chunk, and a file that has none has an opaque palette.
priv struct Palette {
  red : Array[Int32]
  green : Array[Int32]
  blue : Array[Int32]
}

///|
/// What makes a sample transparent, in the four ways the format says it.
priv enum Trns {
  /// Nothing: every sample is opaque.
  Opaque
  /// A grey value, or a colour, that means transparent rather than a colour.
  Key(red~ : Int32, green~ : Int32, blue~ : Int32)
  /// One alpha per palette entry.
  Entries(alpha~ : Array[Int32])
}

///|
/// One frame of an APNG while it is being read: where it goes, how long it
/// stays, and the compressed data that has arrived for it so far.
priv struct FrameData {
  width : Int32
  height : Int32
  x : Int32
  y : Int32
  delay_num : Int32
  delay_den : Int32
  dispose : Int32
  blend : Int32
  parts : Array[BytesView]
}

///|
/// Everything a file said, before any of it is turned into pixels.
priv struct Parsed {
  header : Header
  palette : Palette?
  trns : Trns
  metadata : @raster.Metadata
  /// The compressed image: one frame for a still PNG, the first frame for an
  /// APNG whose first frame is the default image.
  data : Array[BytesView]
  /// The frames of an APNG, in order. Empty for a still image.
  frames : Array[FrameData]
  /// How many times the animation plays; 0 means forever.
  plays : Int32
}

///|
/// The image in a PNG file.
///
/// Raises `Refused` on any damage, including a chunk whose CRC does not match.
pub fn decode(
  bytes : BytesView,
  limits? : @raster.Limits,
) -> @raster.Image raise @raster.Refused {
  let limits = limits.unwrap_or(@raster.Limits::default())
  let parsed = parse(bytes, limits)
  let parts = if parsed.data.is_empty() {
    parsed.frames[0].parts
  } else {
    parsed.data
  }
  uncompress(parsed, parts, parsed.header, limits)
}

///|
/// Every frame of an APNG. A PNG that is not animated comes back as one frame
/// covering the whole canvas.
pub fn decode_animation(
  bytes : BytesView,
  limits? : @raster.Limits,
) -> @raster.Animation raise @raster.Refused {
  let limits = limits.unwrap_or(@raster.Limits::default())
  let parsed = parse(bytes, limits)
  let parts = if parsed.data.is_empty() {
    parsed.frames[0].parts
  } else {
    parsed.data
  }
  let picture = uncompress(parsed, parts, parsed.header, limits)
  let canvas_width = parsed.header.width
  let canvas_height = parsed.header.height
  if parsed.frames.is_empty() {
    return @raster.Animation::new(
      canvas_width,
      canvas_height,
      [@raster.Frame::new(picture)],
      metadata=picture.metadata,
    )
  }
  let frames : Array[@raster.Frame] = []
  for frame in parsed.frames {
    let header = {
      width: frame.width,
      height: frame.height,
      depth: parsed.header.depth,
      color: parsed.header.color,
      interlace: parsed.header.interlace,
    }
    let decoded = uncompress(parsed, frame.parts, header, limits)
    frames.push(
      @raster.Frame::new(
        decoded,
        x=frame.x,
        y=frame.y,
        delay=delay_of(frame),
        dispose=dispose_of(frame.dispose),
        blend=blend_of(frame.blend),
      ),
    )
  }
  @raster.Animation::new(
    canvas_width,
    canvas_height,
    frames,
    loops=parsed.plays,
    metadata=picture.metadata,
  )
}

///|
/// A frame's delay in milliseconds. A zero denominator means one hundredth of a
/// second, which is what a file that forgot to say gets.
fn delay_of(frame : FrameData) -> Int32 {
  let denominator = if frame.delay_den == 0 { 100 } else { frame.delay_den }
  (frame.delay_num * 1000 + denominator / 2) / denominator
}

///|
fn dispose_of(code : Int32) -> @raster.Dispose {
  match code {
    1 => @raster.Dispose::Background
    2 => @raster.Dispose::Previous
    _ => @raster.Dispose::Keep
  }
}

///|
fn blend_of(code : Int32) -> @raster.Blend {
  if code == 0 {
    @raster.Blend::Source
  } else {
    @raster.Blend::Over
  }
}

///|
/// Walk the chunk list, checking what can be checked without decompressing
/// anything.
fn parse(
  bytes : BytesView,
  limits : @raster.Limits,
) -> Parsed raise @raster.Refused {
  if bytes.length() < 8 || !bytes[0:8].equal_to_bytes(signature) {
    if bytes.length() < 8 {
      raise @raster.Truncated(at=0, want=8 - bytes.length())
    }
    raise @raster.Unknown(at=0, got=@raster.hex(bytes, 0, 8))
  }
  let cursor = @wire.Cursor::new(bytes)
  cursor.seek(8)
  let mut header : Header? = None
  let mut palette : Palette? = None
  let mut palette_seen = false
  let mut trns : Trns = Opaque
  let mut gamma : Double? = None
  let mut chromaticities : @raster.Chromaticities? = None
  let mut intent : @raster.Intent? = None
  let mut icc : @raster.Icc? = None
  let texts : Array[@raster.Text] = []
  let data : Array[BytesView] = []
  let frames : Array[FrameData] = []
  let mut plays = 0
  let mut seen_actl = false
  let mut frame_open = false
  let mut first_frame_is_default = false
  let mut seen_idat = false
  let mut seen_iend = false
  while !cursor.is_empty() {
    let chunk = read_chunk(cursor, true)
    match chunk.kind {
      "IHDR" => {
        if header is Some(_) {
          raise @raster.Unexpected(
            at=chunk.at,
            got="a second IHDR",
            want="one header",
          )
        }
        header = Some(read_header(chunk, limits))
      }
      "PLTE" => {
        palette = Some(read_palette(chunk))
        palette_seen = true
      }
      "tRNS" => trns = read_trns(chunk, palette)
      "gAMA" => {
        if chunk.data.length() != 4 {
          raise @raster.Truncated(at=chunk.at, want=4 - chunk.data.length())
        }
        let word = be32(chunk.data, 0)
        if word != 0 {
          gamma = Some(word.to_double() / 100_000.0)
        }
      }
      "cHRM" => chromaticities = Some(read_chromaticities(chunk))
      "sRGB" => {
        if chunk.data.length() != 1 {
          raise @raster.Truncated(at=chunk.at, want=1 - chunk.data.length())
        }
        let code = chunk.data[0].to_int()
        intent = @raster.Intent::of(code)
        if intent is None {
          raise @raster.Unexpected(
            at=chunk.at,
            got="intent \{code}",
            want="0 to 3",
          )
        }
      }
      "iCCP" => icc = Some(read_icc(chunk, limits))
      "tEXt" => texts.push(read_text(chunk))
      "zTXt" => texts.push(read_ztxt(chunk, limits))
      "iTXt" => texts.push(read_itxt(chunk, limits))
      "acTL" => {
        if chunk.data.length() < 8 {
          raise @raster.Truncated(at=chunk.at, want=8 - chunk.data.length())
        }
        plays = be32(chunk.data, 4)
        seen_actl = true
      }
      "fcTL" => {
        if !seen_idat {
          first_frame_is_default = true
        }
        frames.push(read_frame(chunk, limits))
        frame_open = true
      }
      "fdAT" => {
        if !frame_open {
          raise @raster.Unexpected(
            at=chunk.at,
            got="fdAT before fcTL",
            want="a frame header",
          )
        }
        if chunk.data.length() < 4 {
          raise @raster.Truncated(at=chunk.at, want=4 - chunk.data.length())
        }
        let payload = chunk.data.clamped_view(start=4, end=chunk.data.length())
        frames[frames.length() - 1].parts.push(payload)
      }
      "IDAT" => {
        seen_idat = true
        if frame_open && first_frame_is_default && frames.length() == 1 {
          frames[0].parts.push(chunk.data)
        } else {
          data.push(chunk.data)
        }
      }
      "IEND" => {
        seen_iend = true
        break
      }
      _ => {
        // A chunk whose first letter is upper case is critical: a decoder that
        // does not know it cannot assume it was safe to ignore.
        let first = chunk.kind[0]
        if first.to_int() >= 65 && first.to_int() <= 90 {
          raise @raster.Unsupported(at=chunk.at, got=chunk.kind)
        }
      }
    }
  }
  let header = match header {
    Some(header) => header
    None => raise @raster.Unexpected(at=8, got="no IHDR", want="a header chunk")
  }
  if !seen_iend {
    raise @raster.Truncated(at=bytes.length(), want=1)
  }
  if data.is_empty() && frames.is_empty() {
    raise @raster.Unexpected(
      at=0,
      got="no image data",
      want="at least one IDAT",
    )
  }
  if header.color == 3 && !palette_seen {
    raise @raster.Unexpected(at=0, got="an indexed image", want="a PLTE chunk")
  }
  if seen_actl && frames.is_empty() {
    raise @raster.Unexpected(
      at=0,
      got="an animation with no frames",
      want="one fcTL or more",
    )
  }
  {
    header,
    palette,
    trns,
    metadata: { gamma, chromaticities, intent, icc, texts, },
    data,
    frames,
    plays,
  }
}
