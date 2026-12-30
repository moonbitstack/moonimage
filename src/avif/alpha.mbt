// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Auxiliary alpha item (`iref`/`auxl` + `auxC`) extraction for AVIF containers.

///|
let alpha_aux_urn : String = "urn:mpeg:mpegB:cicp:systems:auxiliary:alpha"

///|
fn be64(bytes : BytesView, at : Int32) -> Int64 {
  let hi = be32(bytes, at).reinterpret_as_uint().to_uint64()
  let lo = be32(bytes, at + 4).reinterpret_as_uint().to_uint64()
  ((hi << 32) | lo).reinterpret_as_int64()
}

///|
fn ascii_eq_prefix(
  bytes : BytesView,
  at : Int32,
  end : Int32,
  prefix : String,
) -> Bool {
  let n = prefix.length()
  if at + n > end {
    return false
  }
  for i in 0..<n {
    if bytes[at + i].to_int() != prefix[i].to_int() {
      return false
    }
  }
  true
}

///|
/// Read the auxiliary alpha item linked to the primary item via `iref`/`auxl`
/// and tagged with the MPEG auxiliary alpha URN in `auxC`, if present.
pub fn read_alpha_item(bytes : BytesView) -> Item? raise @raster.Refused {
  let top = boxes(bytes, 0, bytes.length())
  let mut meta : Box? = None
  for box in top {
    if box.name == "meta" {
      meta = Some(box)
    }
  }
  let meta = match meta {
    Some(v) => v
    None => return None
  }
  let children = boxes(bytes, meta.at + 4, meta.end)
  let mut primary = -1
  let mut iloc : Box? = None
  let mut iref : Box? = None
  let mut ipco : Box? = None
  let mut ipma : Box? = None
  for child in children {
    if child.name == "pitm" && child.at + 6 <= child.end {
      primary = be16(bytes, child.at + 4)
    } else if child.name == "iloc" {
      iloc = Some(child)
    } else if child.name == "iref" {
      iref = Some(child)
    } else if child.name == "iprp" {
      for nested in boxes(bytes, child.at, child.end) {
        if nested.name == "ipco" {
          ipco = Some(nested)
        } else if nested.name == "ipma" {
          ipma = Some(nested)
        }
      }
    }
  }
  if primary < 0 {
    return None
  }
  let iref = match iref {
    Some(v) => v
    None => return None
  }
  let iloc = match iloc {
    Some(v) => v
    None => return None
  }
  let iref_ver = if iref.at < iref.end { bytes[iref.at].to_int() } else { 0 }
  let candidates : Array[Int32] = []
  for ref_box in boxes(bytes, iref.at + 4, iref.end) {
    if ref_box.name != "auxl" {
      continue
    }
    let id_bytes = if iref_ver == 0 { 2 } else { 4 }
    if ref_box.at + id_bytes + 2 > ref_box.end {
      continue
    }
    let from_id = be_of(bytes, ref_box.at, id_bytes)
    let ref_count = be16(bytes, ref_box.at + id_bytes)
    let mut cur = ref_box.at + id_bytes + 2
    for _ in 0..<ref_count {
      if cur + id_bytes > ref_box.end {
        break
      }
      let to_id = be_of(bytes, cur, id_bytes)
      cur = cur + id_bytes
      if to_id == primary {
        candidates.push(from_id)
      }
    }
  }
  if candidates.is_empty() {
    return None
  }
  let container = match ipco {
    Some(v) => boxes(bytes, v.at, v.end)
    None => return None
  }
  let extents = read_iloc(bytes, iloc.at, iloc.end)
  for aux_id in candidates {
    let wanted = match ipma {
      Some(v) => read_ipma(bytes, v.at, v.end, aux_id)
      None => []
    }
    let mut is_alpha = false
    let mut width = 0
    let mut height = 0
    let mut channels = 1
    let mut bits = 8
    let mut config : CodecConfig? = None
    let mut full_range = true
    for i in 0..<container.length() {
      if !wanted_property(wanted, i + 1) {
        continue
      }
      let b = container[i]
      if b.name == "auxC" {
        if ascii_eq_prefix(bytes, b.at + 4, b.end, alpha_aux_urn) {
          is_alpha = true
        }
      } else if b.name == "ispe" && b.at + 12 <= b.end {
        width = be32(bytes, b.at + 4)
        height = be32(bytes, b.at + 8)
      } else if b.name == "pixi" && b.at + 6 <= b.end {
        channels = bytes[b.at + 4].to_int()
        bits = bytes[b.at + 5].to_int()
      } else if b.name == "av1C" {
        config = Some(read_codec_config(bytes, b.at, b.end))
      } else if b.name == "colr" &&
        b.at + 11 <= b.end &&
        fourcc(bytes, b.at) == "nclx" {
        full_range = (bytes[b.at + 10].to_int() & 0x80) != 0
      }
    }
    if !is_alpha {
      continue
    }
    let cfg = match config {
      Some(v) => v
      None => continue
    }
    for ext in extents {
      if ext.id == aux_id &&
        ext.at >= 0 &&
        ext.length > 0 &&
        ext.at.to_int64() + ext.length.to_int64() <= bytes.length().to_int64() {
        return Some({
          data: bytes[ext.at:ext.at + ext.length].to_owned(),
          width,
          height,
          channels,
          bits,
          config: cfg,
          primaries: 1,
          transfer: 13,
          matrix: 6,
          full_range,
        })
      }
    }
  }
  None
}
