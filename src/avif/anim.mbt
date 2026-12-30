// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Multi-frame AVIF image sequences (`avis` / `moov` `trak` sample tables).

///|
/// A single sample in an AVIF sequence track: its AV1 OBU payload and frame
/// duration in milliseconds.
pub(all) struct SequenceSample {
  data : Bytes
  delay : Int32
}

///|
/// Extract sample payloads and millisecond durations from an `avis` image
/// sequence track inside `moov/trak/mdia/minf/stbl`. Returns an empty array
/// if the file has no picture sequence track.
pub fn read_sequence_samples(
  bytes : BytesView,
) -> Array[SequenceSample] raise @raster.Refused {
  let top = boxes(bytes, 0, bytes.length())
  let mut moov : Box? = None
  for box in top {
    if box.name == "moov" {
      moov = Some(box)
    }
  }
  let moov = match moov {
    Some(v) => v
    None => return []
  }
  for child in boxes(bytes, moov.at, moov.end) {
    if child.name != "trak" {
      continue
    }
    let mut mdia : Box? = None
    for tc in boxes(bytes, child.at, child.end) {
      if tc.name == "mdia" {
        mdia = Some(tc)
      }
    }
    let mdia = match mdia {
      Some(v) => v
      None => continue
    }
    let mut timescale = 1000
    let mut is_pict = false
    let mut minf : Box? = None
    for mc in boxes(bytes, mdia.at, mdia.end) {
      if mc.name == "mdhd" && mc.at + 16 <= mc.end {
        let ver = bytes[mc.at].to_int()
        let off = if ver == 1 { mc.at + 20 } else { mc.at + 12 }
        if off + 4 <= mc.end {
          let ts = be32(bytes, off)
          if ts > 0 {
            timescale = ts
          }
        }
      } else if mc.name == "hdlr" && mc.at + 12 <= mc.end {
        let htype = fourcc(bytes, mc.at + 8)
        if htype == "pict" || htype == "vide" {
          is_pict = true
        }
      } else if mc.name == "minf" {
        minf = Some(mc)
      }
    }
    if !is_pict {
      continue
    }
    let minf = match minf {
      Some(v) => v
      None => continue
    }
    let mut stbl : Box? = None
    for ic in boxes(bytes, minf.at, minf.end) {
      if ic.name == "stbl" {
        stbl = Some(ic)
      }
    }
    let stbl = match stbl {
      Some(v) => v
      None => continue
    }
    let sizes : Array[Int32] = []
    let chunk_offsets : Array[Int64] = []
    let stsc_entries : Array[(Int32, Int32)] = []
    let deltas : Array[Int32] = []
    for sc in boxes(bytes, stbl.at, stbl.end) {
      if sc.name == "stsz" && sc.at + 12 <= sc.end {
        let def_size = be32(bytes, sc.at + 4)
        let count = be32(bytes, sc.at + 8)
        if def_size > 0 {
          for _ in 0..<count {
            sizes.push(def_size)
          }
        } else {
          for i in 0..<count {
            let p = sc.at + 12 + i * 4
            if p + 4 <= sc.end {
              sizes.push(be32(bytes, p))
            }
          }
        }
      } else if sc.name == "stco" && sc.at + 8 <= sc.end {
        let count = be32(bytes, sc.at + 4)
        for i in 0..<count {
          let p = sc.at + 8 + i * 4
          if p + 4 <= sc.end {
            chunk_offsets.push(
              be32(bytes, p)
              .reinterpret_as_uint()
              .to_uint64()
              .reinterpret_as_int64(),
            )
          }
        }
      } else if sc.name == "co64" && sc.at + 8 <= sc.end {
        let count = be32(bytes, sc.at + 4)
        for i in 0..<count {
          let p = sc.at + 8 + i * 8
          if p + 8 <= sc.end {
            chunk_offsets.push(be64(bytes, p))
          }
        }
      } else if sc.name == "stsc" && sc.at + 8 <= sc.end {
        let count = be32(bytes, sc.at + 4)
        for i in 0..<count {
          let p = sc.at + 8 + i * 12
          if p + 12 <= sc.end {
            stsc_entries.push((be32(bytes, p), be32(bytes, p + 4)))
          }
        }
      } else if sc.name == "stts" && sc.at + 8 <= sc.end {
        let count = be32(bytes, sc.at + 4)
        for i in 0..<count {
          let p = sc.at + 8 + i * 8
          if p + 8 <= sc.end {
            let scnt = be32(bytes, p)
            let sdelta = be32(bytes, p + 4)
            let ms = (sdelta.to_int64() * 1000L / timescale.to_int64()).to_int()
            for _ in 0..<scnt {
              deltas.push(ms)
            }
          }
        }
      }
    }
    if sizes.is_empty() || chunk_offsets.is_empty() {
      continue
    }
    let out : Array[SequenceSample] = []
    let mut sample_idx = 0
    for c_idx in 0..<chunk_offsets.length() {
      let chunk_num = c_idx + 1
      let mut spc = 1
      for e in stsc_entries {
        if chunk_num >= e.0 {
          spc = e.1
        }
      }
      let mut off = chunk_offsets[c_idx]
      for _ in 0..<spc {
        if sample_idx >= sizes.length() {
          break
        }
        let sz = sizes[sample_idx]
        if off < 0L ||
          sz <= 0 ||
          off + sz.to_int64() > bytes.length().to_int64() {
          raise @raster.Truncated(at=off.to_int(), want=sz)
        }
        let start = off.to_int()
        let delay = if sample_idx < deltas.length() {
          deltas[sample_idx]
        } else {
          0
        }
        out.push({ data: bytes[start:start + sz].to_owned(), delay, })
        off = off + sz.to_int64()
        sample_idx = sample_idx + 1
      }
    }
    return out
  }
  []
}

///|
/// Convert decoded YUV planes (plus optional alpha plane) to an RGBA8 image.
fn planes_to_image(
  planes : FrameBuffer,
  matrix : Int32,
  full_range : Bool,
  alpha : FrameBuffer?,
) -> @raster.Image raise @raster.Refused {
  let width = planes.width
  let height = planes.height
  let pixels : FixedArray[Byte] = FixedArray::make(width * height * 4, b'\xff')
  let coefficients = colour_matrix(if matrix != 0 { matrix } else { 6 })
  for y in 0..<height {
    for x in 0..<width {
      let yy = planes.y.get(x, y)
      let cx = x >> planes.ss_hor
      let cy = y >> planes.ss_ver
      let u = if planes.monochrome { 128 } else { planes.u.get(cx, cy) }
      let v = if planes.monochrome { 128 } else { planes.v.get(cx, cy) }
      let (r, g, b) = to_rgb(yy, u, v, coefficients, full_range)
      let at = (y * width + x) * 4
      pixels[at] = r.to_byte()
      pixels[at + 1] = g.to_byte()
      pixels[at + 2] = b.to_byte()
      match alpha {
        Some(ap) =>
          if x < ap.width && y < ap.height {
            pixels[at + 3] = clip8(ap.y.get(x, y)).to_byte()
          }
        None => ()
      }
    }
  }
  @raster.Image::of(
    width,
    height,
    @raster.PixelFormat::Rgba8,
    Bytes::from_array(pixels),
  )
}

///|
/// Decode an AVIF image or animated `avis` sequence into an `@raster.Animation`.
pub fn decode_animation(
  bytes : BytesView,
  limits? : @raster.Limits,
) -> @raster.Animation raise @raster.Refused {
  let lim = limits.unwrap_or(@raster.Limits::default())
  let samples = read_sequence_samples(bytes)
  if !samples.is_empty() {
    let base_item = read_item(bytes)
    let frames : Array[@raster.Frame] = []
    for sample in samples {
      let item = { ..base_item, data: sample.data, }
      let headers = read_headers(item)
      let planes = decode_frame(headers, limits=lim)
      let img = planes_to_image(planes, item.matrix, item.full_range, None)
      frames.push(@raster.Frame::new(img, delay=sample.delay))
    }
    let w = frames[0].image.width
    let h = frames[0].image.height
    return @raster.Animation::new(
      w,
      h,
      frames,
      metadata=frames[0].image.metadata,
    )
  }
  let item = read_item(bytes)
  let headers = read_headers(item)
  let planes = decode_frame(headers, limits=lim)
  let alpha = match read_alpha_item(bytes) {
    Some(ai) => {
      let ah = read_headers(ai)
      Some(decode_frame(ah, limits=lim))
    }
    None => None
  }
  let img = planes_to_image(planes, item.matrix, item.full_range, alpha)
  @raster.Animation::new(
    img.width,
    img.height,
    [@raster.Frame::new(img)],
    metadata=img.metadata,
  )
}
