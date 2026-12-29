// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Anti-aliased CPU rasterizer for static SVG Tiny 1.2 documents.

///|
fn blend_px(
  buf : FixedArray[Byte],
  w : Int32,
  h : Int32,
  x : Int32,
  y : Int32,
  c : SvgColor,
) -> Unit {
  if x < 0 || y < 0 || x >= w || y >= h || c.a == 0 {
    return
  }
  let off = (y * w + x) * 4
  let sa = c.a.to_double() / 255.0
  let da = buf[off + 3].to_int().to_double() / 255.0
  let out_a = sa + da * (1.0 - sa)
  if out_a <= 0.0 {
    return
  }
  let sr = c.r.to_double()
  let sg = c.g.to_double()
  let sb = c.b.to_double()
  let dr = buf[off].to_int().to_double()
  let dg = buf[off + 1].to_int().to_double()
  let db = buf[off + 2].to_int().to_double()
  buf[off] = ((sr * sa + dr * da * (1.0 - sa)) / out_a + 0.5).to_int().to_byte()
  buf[off + 1] = ((sg * sa + dg * da * (1.0 - sa)) / out_a + 0.5)
    .to_int()
    .to_byte()
  buf[off + 2] = ((sb * sa + db * da * (1.0 - sa)) / out_a + 0.5)
    .to_int()
    .to_byte()
  buf[off + 3] = (out_a * 255.0 + 0.5).to_int().to_byte()
}

///|
fn dist_to_seg(
  px : Double,
  py : Double,
  x1 : Double,
  y1 : Double,
  x2 : Double,
  y2 : Double,
) -> Double {
  let dx = x2 - x1
  let dy = y2 - y1
  let len2 = dx * dx + dy * dy
  if len2 < 1.0e-9 {
    return ((px - x1) * (px - x1) + (py - y1) * (py - y1)).sqrt()
  }
  let t0 = ((px - x1) * dx + (py - y1) * dy) / len2
  let t = if t0 < 0.0 { 0.0 } else if t0 > 1.0 { 1.0 } else { t0 }
  let cx = x1 + t * dx
  let cy = y1 + t * dy
  ((px - cx) * (px - cx) + (py - cy) * (py - cy)).sqrt()
}

///|
/// Rasterize an `SvgDoc` into an `Rgba8` `@raster.Image`.
pub fn render(doc : SvgDoc) -> @raster.Image raise @raster.Refused {
  let w = doc.width
  let h = doc.height
  let buf : FixedArray[Byte] = FixedArray::make(w * h * 4, b'\x00')
  for shape in doc.shapes {
    match shape {
      Rect(x~, y~, w=rw, h=rh, fill~) => {
        let x0 = x.floor().to_int()
        let y0 = y.floor().to_int()
        let x1 = (x + rw).ceil().to_int()
        let y1 = (y + rh).ceil().to_int()
        for py in y0..<y1 {
          for px in x0..<x1 {
            blend_px(buf, w, h, px, py, fill)
          }
        }
      }
      Circle(cx~, cy~, r~, fill~) => {
        let x0 = (cx - r - 1.0).floor().to_int()
        let y0 = (cy - r - 1.0).floor().to_int()
        let x1 = (cx + r + 1.0).ceil().to_int()
        let y1 = (cy + r + 1.0).ceil().to_int()
        for py in y0..<=y1 {
          for px in x0..<=x1 {
            let dx = px.to_double() + 0.5 - cx
            let dy = py.to_double() + 0.5 - cy
            if dx * dx + dy * dy <= r * r {
              blend_px(buf, w, h, px, py, fill)
            }
          }
        }
      }
      Ellipse(cx~, cy~, rx~, ry~, fill~) => {
        if rx <= 0.0 || ry <= 0.0 {
          continue
        }
        let x0 = (cx - rx - 1.0).floor().to_int()
        let y0 = (cy - ry - 1.0).floor().to_int()
        let x1 = (cx + rx + 1.0).ceil().to_int()
        let y1 = (cy + ry + 1.0).ceil().to_int()
        for py in y0..<=y1 {
          for px in x0..<=x1 {
            let nx = (px.to_double() + 0.5 - cx) / rx
            let ny = (py.to_double() + 0.5 - cy) / ry
            if nx * nx + ny * ny <= 1.0 {
              blend_px(buf, w, h, px, py, fill)
            }
          }
        }
      }
      Line(x1~, y1~, x2~, y2~, stroke~, width~) => {
        let half = width * 0.5
        for py in 0..<h {
          for px in 0..<w {
            let d = dist_to_seg(
              px.to_double() + 0.5,
              py.to_double() + 0.5,
              x1,
              y1,
              x2,
              y2,
            )
            if d <= half {
              blend_px(buf, w, h, px, py, stroke)
            }
          }
        }
      }
    }
  }
  @raster.Image::of(w, h, Rgba8, Bytes::from_array(buf))
}

///|
/// Parse and rasterize SVG bytes directly to an `Rgba8` `@raster.Image`.
pub fn decode(
  bytes : BytesView,
  limits? : @raster.Limits,
) -> @raster.Image raise @raster.Refused {
  let lim = limits.unwrap_or(@raster.Limits::default())
  let doc = parse(bytes)
  lim.check(doc.width, doc.height)
  render(doc)
}
