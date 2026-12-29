// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Premultiplied linear-light mipmap chain generation with optional normal-map
// renormalization and alpha-to-coverage preservation.

///|
/// Options controlling mipmap chain generation.
#derive(Eq, Debug)
pub(all) struct MipConfig {
  /// Resampling filter used to downsample each mip level.
  sampling : Sampling
  /// Maximum number of levels to emit (including level 0). `0` means full chain to `1x1`.
  max_levels : Int32
  /// Renormalize RGB vectors as tangent-space normals on every level.
  normal_map : Bool
  /// Optional alpha-test cutoff in `[0, 1]`. When set, scales alpha per level
  /// to preserve the fraction of pixels passing `a >= cutoff` from level 0.
  alpha_cutoff : Double?
}

///|
pub extend MipConfig with Eq::{equal, not_equal}

///|
pub extend MipConfig with Debug::{to_repr}

///|
/// Default mipmap configuration using `AreaBox` downsampling to `1x1`.
pub fn MipConfig::default() -> MipConfig {
  { sampling: AreaBox, max_levels: 0, normal_map: false, alpha_cutoff: None, }
}

///|
fn alpha_coverage(img : Image, cutoff : Double) -> Double {
  let total = (img.width * img.height).to_double()
  if total <= 0.0 {
    return 0.0
  }
  let mut pass = 0
  let bpp = img.format.bytes()
  for y in 0..<img.height {
    for x in 0..<img.width {
      if read_pixel(img.pixels, y * img.stride + x * bpp, img.format).a >=
        cutoff {
        pass = pass + 1
      }
    }
  }
  pass.to_double() / total
}

///|
fn scale_alpha(img : Image, factor : Double) -> Image {
  let bpp = img.format.bytes()
  let stride = img.width * bpp
  let out : FixedArray[Byte] = FixedArray::make(stride * img.height, b'\x00')
  for y in 0..<img.height {
    for x in 0..<img.width {
      let p = read_pixel(img.pixels, y * img.stride + x * bpp, img.format)
      let a = clamp_unit(p.a * factor)
      write_pixel(out, y * stride + x * bpp, img.format, {
        r: p.r,
        g: p.g,
        b: p.b,
        a,
      })
    }
  }
  assemble(
    img.width,
    img.height,
    img.format,
    out,
    img.premultiplied,
    img.metadata,
  )
}

///|
fn preserve_coverage(img : Image, target : Double, cutoff : Double) -> Image {
  let mut lo = 0.25
  let mut hi = 4.0
  let mut best = img
  for _ in 0..<10 {
    let mid = (lo + hi) * 0.5
    let cand = scale_alpha(img, mid)
    let cov = alpha_coverage(cand, cutoff)
    best = cand
    if cov < target {
      lo = mid
    } else {
      hi = mid
    }
  }
  best
}

///|
fn renormalize_normals(img : Image) -> Image {
  let bpp = img.format.bytes()
  let stride = img.width * bpp
  let out : FixedArray[Byte] = FixedArray::make(stride * img.height, b'\x00')
  for y in 0..<img.height {
    for x in 0..<img.width {
      let p = read_pixel(img.pixels, y * img.stride + x * bpp, img.format)
      let nx = p.r * 2.0 - 1.0
      let ny = p.g * 2.0 - 1.0
      let nz = p.b * 2.0 - 1.0
      let len = (nx * nx + ny * ny + nz * nz).sqrt()
      let inv = if len > 1.0e-6 { 1.0 / len } else { 0.0 }
      let rx = if len > 1.0e-6 { nx * inv * 0.5 + 0.5 } else { 0.5 }
      let ry = if len > 1.0e-6 { ny * inv * 0.5 + 0.5 } else { 0.5 }
      let rz = if len > 1.0e-6 { nz * inv * 0.5 + 0.5 } else { 1.0 }
      write_pixel(out, y * stride + x * bpp, img.format, {
        r: rx,
        g: ry,
        b: rz,
        a: p.a,
      })
    }
  }
  assemble(
    img.width,
    img.height,
    img.format,
    out,
    img.premultiplied,
    img.metadata,
  )
}

///|
/// Generate a mipmap chain starting with `self` as level 0.
pub fn Image::mipmaps(
  self : Image,
  config? : MipConfig,
) -> Array[Image] raise Refused {
  let cfg = config.unwrap_or(MipConfig::default())
  if self.width <= 0 || self.height <= 0 {
    return []
  }
  let target_cov = match cfg.alpha_cutoff {
    Some(c) => alpha_coverage(self, c)
    None => 0.0
  }
  let chain : Array[Image] = [self]
  let mut cur = self
  while cur.width > 1 || cur.height > 1 {
    if cfg.max_levels > 0 && chain.length() >= cfg.max_levels {
      break
    }
    let nw = if cur.width / 2 < 1 { 1 } else { cur.width / 2 }
    let nh = if cur.height / 2 < 1 { 1 } else { cur.height / 2 }
    let mut next = cur.scale(nw, nh, sampling=cfg.sampling)
    if cfg.normal_map {
      next = renormalize_normals(next)
    }
    match cfg.alpha_cutoff {
      Some(c) => next = preserve_coverage(next, target_cov, c)
      None => ()
    }
    chain.push(next)
    cur = next
  }
  chain
}
