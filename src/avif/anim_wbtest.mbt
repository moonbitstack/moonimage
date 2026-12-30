// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
fn push_be32(out : Array[Byte], v : Int32) -> Unit {
  out.push(((v >> 24) & 0xFF).to_byte())
  out.push(((v >> 16) & 0xFF).to_byte())
  out.push(((v >> 8) & 0xFF).to_byte())
  out.push((v & 0xFF).to_byte())
}

///|
fn push_fourcc(out : Array[Byte], s : String) -> Unit {
  for i in 0..<4 {
    out.push(s[i].to_int().to_byte())
  }
}

///|
fn make_box(name : String, payload : Array[Byte]) -> Array[Byte] {
  let out : Array[Byte] = []
  push_be32(out, 8 + payload.length())
  push_fourcc(out, name)
  for b in payload {
    out.push(b)
  }
  out
}

///|
/// Build a minimal 2-frame `avis` container around two real AV1 payloads so
/// `decode_animation` exercises `moov/trak/mdia/minf/stbl`.
fn make_avis_two_frames(
  base_avif : Bytes,
  sample : Bytes,
  delay_ms : Int32,
) -> Bytes {
  // mdhd (v0, timescale = 1000)
  let mdhd_p : Array[Byte] = []
  for _ in 0..<12 {
    mdhd_p.push(b'\x00')
  }
  push_be32(mdhd_p, 1000)
  for _ in 0..<8 {
    mdhd_p.push(b'\x00')
  }
  let mdhd = make_box("mdhd", mdhd_p)
  // hdlr (handler_type = "pict")
  let hdlr_p : Array[Byte] = []
  for _ in 0..<8 {
    hdlr_p.push(b'\x00')
  }
  push_fourcc(hdlr_p, "pict")
  for _ in 0..<12 {
    hdlr_p.push(b'\x00')
  }
  let hdlr = make_box("hdlr", hdlr_p)
  // stts: 2 samples of `delay_ms`
  let stts_p : Array[Byte] = []
  push_be32(stts_p, 0)
  push_be32(stts_p, 1)
  push_be32(stts_p, 2)
  push_be32(stts_p, delay_ms)
  let stts = make_box("stts", stts_p)
  // stsz: uniform size = sample.length(), count = 2
  let stsz_p : Array[Byte] = []
  push_be32(stsz_p, 0)
  push_be32(stsz_p, sample.length())
  push_be32(stsz_p, 2)
  let stsz = make_box("stsz", stsz_p)
  // stsc: 1 chunk with 2 samples per chunk
  let stsc_p : Array[Byte] = []
  push_be32(stsc_p, 0)
  push_be32(stsc_p, 1)
  push_be32(stsc_p, 1)
  push_be32(stsc_p, 2)
  push_be32(stsc_p, 1)
  let stsc = make_box("stsc", stsc_p)
  // Compute final stco offset = base_avif.length() + moov_size + 8 (mdat header)
  let stco_placeholder : Array[Byte] = []
  push_be32(stco_placeholder, 0)
  push_be32(stco_placeholder, 1)
  push_be32(stco_placeholder, 0)
  let stco_dummy = make_box("stco", stco_placeholder)
  fn wrap_moov(stco : Array[Byte]) -> Array[Byte] {
    let stbl_p : Array[Byte] = []
    for b in stts {
      stbl_p.push(b)
    }
    for b in stsz {
      stbl_p.push(b)
    }
    for b in stsc {
      stbl_p.push(b)
    }
    for b in stco {
      stbl_p.push(b)
    }
    let stbl = make_box("stbl", stbl_p)
    let minf = make_box("minf", stbl)
    let mdia_p : Array[Byte] = []
    for b in mdhd {
      mdia_p.push(b)
    }
    for b in hdlr {
      mdia_p.push(b)
    }
    for b in minf {
      mdia_p.push(b)
    }
    let mdia = make_box("mdia", mdia_p)
    let trak = make_box("trak", mdia)
    make_box("moov", trak)
  }
  let moov_dummy = wrap_moov(stco_dummy)
  let data_off = base_avif.length() + moov_dummy.length() + 8
  let stco_p : Array[Byte] = []
  push_be32(stco_p, 0)
  push_be32(stco_p, 1)
  push_be32(stco_p, data_off)
  let moov = wrap_moov(make_box("stco", stco_p))
  let mdat_p : Array[Byte] = []
  for _ in 0..<2 {
    for i in 0..<sample.length() {
      mdat_p.push(sample[i])
    }
  }
  let mdat = make_box("mdat", mdat_p)
  let out : Array[Byte] = []
  for i in 0..<base_avif.length() {
    out.push(base_avif[i])
  }
  for b in moov {
    out.push(b)
  }
  for b in mdat {
    out.push(b)
  }
  Bytes::from_array(out)
}

///|
test "AVIF still decode_animation wraps single frame" {
  let (_, w, h, bytes, _) = avif_samples[0]
  let anim = decode_animation(bytes)
  assert_eq(anim.width, w)
  assert_eq(anim.height, h)
  assert_eq(anim.frames.length(), 1)
  assert_true(read_alpha_item(bytes) is None)
}

///|
test "AVIF sequence decode_animation parses avis moov/trak frames and delays" {
  let (_, w, h, bytes, _) = avif_samples[0]
  let item = read_item(bytes)
  let avis = make_avis_two_frames(bytes, item.data, 120)
  let samples = read_sequence_samples(avis)
  assert_eq(samples.length(), 2)
  assert_eq(samples[0].delay, 120)
  assert_eq(samples[1].delay, 120)
  let anim = decode_animation(avis)
  assert_eq(anim.width, w)
  assert_eq(anim.height, h)
  assert_eq(anim.frames.length(), 2)
  assert_eq(anim.frames[0].delay, 120)
  assert_eq(anim.frames[1].delay, 120)
}
