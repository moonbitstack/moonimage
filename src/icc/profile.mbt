// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Pure MoonBit ICC v2/v4 profile parser (matrix + curv/para TRC) bridged to `moonrgba`.

///|
/// Parsed tone reproduction curve (`curv` or `para`).
#derive(Eq, Debug)
pub(all) enum Trc {
  Gamma(Double)
  Table(Array[Double])
  Parametric(Array[Double])
}

///|
pub extend Trc with Eq::{equal, not_equal}

///|
pub extend Trc with Debug::{to_repr}

///|
/// Evaluate a normalized TRC curve on `x` in `[0, 1]`.
pub fn Trc::eval(self : Trc, x : Double) -> Double {
  let v = if x <= 0.0 { 0.0 } else if x >= 1.0 { 1.0 } else { x }
  match self {
    Gamma(g) => @math.pow(v, g)
    Table(lut) => {
      let n = lut.length()
      if n == 0 {
        v
      } else if n == 1 {
        @math.pow(v, lut[0])
      } else {
        let pos = v * (n - 1).to_double()
        let i0 = pos.floor().to_int()
        let i1 = if i0 + 1 < n { i0 + 1 } else { i0 }
        let t = pos - i0.to_double()
        lut[i0] * (1.0 - t) + lut[i1] * t
      }
    }
    Parametric(p) => {
      if p.is_empty() {
        return v
      }
      let g = p[0]
      if p.length() == 1 {
        @math.pow(v, g)
      } else {
        let a = p[1]
        let b = if p.length() > 2 { p[2] } else { 0.0 }
        let c = if p.length() > 3 { p[3] } else { 0.0 }
        let d = if p.length() > 4 { p[4] } else { 0.0 }
        if v >= d {
          @math.pow(a * v + b, g)
        } else {
          c * v
        }
      }
    }
  }
}

///|
/// Parsed ICC v2/v4 RGB matrix profile.
#derive(Eq, Debug)
pub(all) struct Profile {
  version_major : Int32
  version_minor : Int32
  color_space : String
  pcs : String
  r_xyz : (Double, Double, Double)
  g_xyz : (Double, Double, Double)
  b_xyz : (Double, Double, Double)
  r_trc : Trc
  g_trc : Trc
  b_trc : Trc
}

///|
pub extend Profile with Eq::{equal, not_equal}

///|
pub extend Profile with Debug::{to_repr}

///|
fn be32(b : BytesView, off : Int32) -> Int32 {
  (b[off].to_int() << 24) |
  (b[off + 1].to_int() << 16) |
  (b[off + 2].to_int() << 8) |
  b[off + 3].to_int()
}

///|
fn be16(b : BytesView, off : Int32) -> Int32 {
  (b[off].to_int() << 8) | b[off + 1].to_int()
}

///|
fn s15f16(b : BytesView, off : Int32) -> Double {
  be32(b, off).to_double() / 65536.0
}

///|
fn tag_ascii(b : BytesView, off : Int32) -> String {
  String::from_array([
    b[off].to_int().unsafe_to_char(),
    b[off + 1].to_int().unsafe_to_char(),
    b[off + 2].to_int().unsafe_to_char(),
    b[off + 3].to_int().unsafe_to_char(),
  ])
}

///|
fn parse_trc(b : BytesView, off : Int32, len : Int32) -> Trc {
  if len < 12 || off + len > b.length() {
    return Gamma(2.2)
  }
  let sig = tag_ascii(b, off)
  if sig == "curv" {
    let n = be32(b, off + 8)
    if n == 0 {
      return Gamma(1.0)
    }
    if n == 1 && len >= 14 {
      return Gamma(be16(b, off + 12).to_double() / 256.0)
    }
    let lut : Array[Double] = []
    let max_n = if off + 12 + n * 2 <= b.length() { n } else { 0 }
    for i in 0..<max_n {
      lut.push(be16(b, off + 12 + i * 2).to_double() / 65535.0)
    }
    Table(lut)
  } else if sig == "para" && len >= 16 {
    let fn_type = be16(b, off + 8)
    let count = match fn_type {
      0 => 1
      1 => 3
      2 => 4
      3 => 5
      _ => 7
    }
    let params : Array[Double] = []
    for i in 0..<count {
      if off + 12 + (i + 1) * 4 <= b.length() {
        params.push(s15f16(b, off + 12 + i * 4))
      }
    }
    Parametric(params)
  } else {
    Gamma(2.2)
  }
}

///|
fn parse_xyz(
  b : BytesView,
  off : Int32,
  len : Int32,
) -> (Double, Double, Double) {
  if len < 20 || off + 20 > b.length() {
    return (0.0, 0.0, 0.0)
  }
  (s15f16(b, off + 8), s15f16(b, off + 12), s15f16(b, off + 16))
}

///|
/// Parse an ICC v2/v4 RGB profile header and matrix/TRC tags.
pub fn parse_profile(bytes : BytesView) -> Profile raise @raster.Refused {
  if bytes.length() < 132 {
    raise @raster.Truncated(at=0, want=132)
  }
  if tag_ascii(bytes, 36) != "acsp" {
    raise @raster.Unexpected(at=36, got=tag_ascii(bytes, 36), want="acsp")
  }
  let version_major = bytes[8].to_int()
  let version_minor = (bytes[9].to_int() >> 4) & 0x0F
  let color_space = tag_ascii(bytes, 16)
  let pcs = tag_ascii(bytes, 20)
  let tag_count = be32(bytes, 128)
  let mut r_xyz = (0.4361, 0.2225, 0.0139)
  let mut g_xyz = (0.3851, 0.7169, 0.0971)
  let mut b_xyz = (0.1431, 0.0606, 0.7141)
  let mut r_trc : Trc = Gamma(2.2)
  let mut g_trc : Trc = Gamma(2.2)
  let mut b_trc : Trc = Gamma(2.2)
  for i in 0..<tag_count {
    let base = 132 + i * 12
    if base + 12 > bytes.length() {
      break
    }
    let sig = tag_ascii(bytes, base)
    let off = be32(bytes, base + 4)
    let len = be32(bytes, base + 8)
    match sig {
      "rXYZ" => r_xyz = parse_xyz(bytes, off, len)
      "gXYZ" => g_xyz = parse_xyz(bytes, off, len)
      "bXYZ" => b_xyz = parse_xyz(bytes, off, len)
      "rTRC" => r_trc = parse_trc(bytes, off, len)
      "gTRC" => g_trc = parse_trc(bytes, off, len)
      "bTRC" => b_trc = parse_trc(bytes, off, len)
      _ => ()
    }
  }
  {
    version_major,
    version_minor,
    color_space,
    pcs,
    r_xyz,
    g_xyz,
    b_xyz,
    r_trc,
    g_trc,
    b_trc,
  }
}

///|
/// Convert an encoded RGB triplet in this profile's space to `@moonrgba.Color`
/// via linear D50 XYZ -> sRGB D65 approximation.
pub fn Profile::to_rgba(
  self : Profile,
  r : Double,
  g : Double,
  b : Double,
  a? : Double,
) -> @moonrgba.Color {
  let lr = self.r_trc.eval(r)
  let lg = self.g_trc.eval(g)
  let lb = self.b_trc.eval(b)
  let x = self.r_xyz.0 * lr + self.g_xyz.0 * lg + self.b_xyz.0 * lb
  let y = self.r_xyz.1 * lr + self.g_xyz.1 * lg + self.b_xyz.1 * lb
  let z = self.r_xyz.2 * lr + self.g_xyz.2 * lg + self.b_xyz.2 * lb
  // D50 XYZ -> linear sRGB
  let sr = 3.1338561 * x - 1.6168667 * y - 0.4906146 * z
  let sg = -0.9787684 * x + 1.9161415 * y + 0.0334540 * z
  let sb = 0.0719453 * x - 0.2289914 * y + 1.4052427 * z
  @moonrgba.Color::srgb(
    enc_srgb(sr),
    enc_srgb(sg),
    enc_srgb(sb),
    alpha=a.unwrap_or(1.0),
  )
}

///|
fn enc_srgb(v : Double) -> Double {
  let c = if v <= 0.0 { 0.0 } else if v >= 1.0 { 1.0 } else { v }
  if c <= 0.0031308 {
    12.92 * c
  } else {
    1.055 * @math.pow(c, 1.0 / 2.4) - 0.055
  }
}
