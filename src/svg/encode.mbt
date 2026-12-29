// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Serializer for static SVG Tiny 1.2 documents.

///|
fn hex2(v : Int32) -> String {
  let digits = "0123456789abcdef"
  let c = if v < 0 { 0 } else if v > 255 { 255 } else { v }
  String::from_array([
    digits[(c >> 4) & 15].to_int().unsafe_to_char(),
    digits[c & 15].to_int().unsafe_to_char(),
  ])
}

///|
fn fmt_color(c : SvgColor) -> String {
  if c.a == 0 {
    "none"
  } else {
    "#" + hex2(c.r) + hex2(c.g) + hex2(c.b)
  }
}

///|
/// Serialize an `SvgDoc` as UTF-8 SVG XML bytes.
pub fn encode_doc(doc : SvgDoc) -> Bytes {
  let out = StringBuilder()
  out.write_string(
    "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\{doc.width}\" height=\"\{doc.height}\">\n",
  )
  for shape in doc.shapes {
    match shape {
      Rect(x~, y~, w~, h~, fill~) =>
        out.write_string(
          "  <rect x=\"\{x}\" y=\"\{y}\" width=\"\{w}\" height=\"\{h}\" fill=\"\{fmt_color(fill)}\"/>\n",
        )
      Circle(cx~, cy~, r~, fill~) =>
        out.write_string(
          "  <circle cx=\"\{cx}\" cy=\"\{cy}\" r=\"\{r}\" fill=\"\{fmt_color(fill)}\"/>\n",
        )
      Ellipse(cx~, cy~, rx~, ry~, fill~) =>
        out.write_string(
          "  <ellipse cx=\"\{cx}\" cy=\"\{cy}\" rx=\"\{rx}\" ry=\"\{ry}\" fill=\"\{fmt_color(fill)}\"/>\n",
        )
      Line(x1~, y1~, x2~, y2~, stroke~, width~) =>
        out.write_string(
          "  <line x1=\"\{x1}\" y1=\"\{y1}\" x2=\"\{x2}\" y2=\"\{y2}\" stroke=\"\{fmt_color(stroke)}\" stroke-width=\"\{width}\"/>\n",
        )
    }
  }
  out.write_string("</svg>\n")
  @utf8.encode(out.to_string())
}
