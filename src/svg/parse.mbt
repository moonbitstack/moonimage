// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Minimal XML parser for static SVG Tiny 1.2 shapes (`rect`, `circle`, `ellipse`, `line`).

///|
fn parse_attr(tag : StringView, name : StringView) -> String? {
  let needle = name.to_owned() + "=\""
  match tag.find(needle) {
    None => None
    Some(idx) => {
      let start = idx + needle.length()
      match tag[start:tag.length()].find("\"") {
        None => None
        Some(len) => Some(tag[start:start + len].to_owned())
      }
    }
  }
}

///|
fn parse_num(s : String?, fallback : Double) -> Double {
  match s {
    None => fallback
    Some(text) => {
      let mut sign = 1.0
      let mut i = 0
      if text.length() > 0 && text[0] == '-' {
        sign = -1.0
        i = 1
      }
      let mut int_part = 0.0
      while i < text.length() {
        let ch = text[i]
        if ch >= '0' && ch <= '9' {
          int_part = int_part * 10.0 + (ch.to_int() - '0'.to_int()).to_double()
          i = i + 1
        } else {
          break
        }
      }
      let mut frac = 0.0
      let mut scale = 0.1
      if i < text.length() && text[i] == '.' {
        i = i + 1
        while i < text.length() {
          let ch = text[i]
          if ch >= '0' && ch <= '9' {
            frac = frac + (ch.to_int() - '0'.to_int()).to_double() * scale
            scale = scale * 0.1
            i = i + 1
          } else {
            break
          }
        }
      }
      sign * (int_part + frac)
    }
  }
}

///|
fn hex_digit(ch : Int32) -> Int32 {
  if ch >= '0'.to_int() && ch <= '9'.to_int() {
    ch - '0'.to_int()
  } else if ch >= 'a'.to_int() && ch <= 'f'.to_int() {
    ch - 'a'.to_int() + 10
  } else if ch >= 'A'.to_int() && ch <= 'F'.to_int() {
    ch - 'A'.to_int() + 10
  } else {
    0
  }
}

///|
fn parse_color(s : String?, fallback : SvgColor) -> SvgColor {
  match s {
    None => fallback
    Some(t) =>
      if t == "none" {
        { r: 0, g: 0, b: 0, a: 0, }
      } else if t == "white" {
        { r: 255, g: 255, b: 255, a: 255, }
      } else if t == "black" {
        { r: 0, g: 0, b: 0, a: 255, }
      } else if t == "red" {
        { r: 255, g: 0, b: 0, a: 255, }
      } else if t == "green" {
        { r: 0, g: 128, b: 0, a: 255, }
      } else if t == "blue" {
        { r: 0, g: 0, b: 255, a: 255, }
      } else if t.length() == 7 && t[0] == '#' {
        {
          r: (hex_digit(t[1].to_int()) << 4) | hex_digit(t[2].to_int()),
          g: (hex_digit(t[3].to_int()) << 4) | hex_digit(t[4].to_int()),
          b: (hex_digit(t[5].to_int()) << 4) | hex_digit(t[6].to_int()),
          a: 255,
        }
      } else {
        fallback
      }
  }
}

///|
/// Return `true` if `bytes` appears to contain an `<svg` document.
pub fn is_svg(bytes : BytesView) -> Bool {
  let limit = if bytes.length() < 256 { bytes.length() } else { 256 }
  let text = String::from_array(
    Array::makei(limit, fn(i) { bytes[i].to_int().unsafe_to_char() }),
  )
  match text.find("<svg") {
    Some(_) => true
    None => false
  }
}

///|
/// Parse static SVG XML bytes into an `SvgDoc`.
pub fn parse(bytes : BytesView) -> SvgDoc raise @raster.Refused {
  let text = String::from_array(
    Array::makei(bytes.length(), fn(i) { bytes[i].to_int().unsafe_to_char() }),
  )
  let mut width = 64
  let mut height = 64
  let shapes : Array[Shape] = []
  let black : SvgColor = { r: 0, g: 0, b: 0, a: 255, }
  let mut pos = 0
  while pos < text.length() {
    match text[pos:text.length()].find("<") {
      None => break
      Some(rel_open) => {
        let open = pos + rel_open
        match text[open:text.length()].find(">") {
          None => break
          Some(rel_close) => {
            let tag = text[open:open + rel_close + 1]
            if tag.has_prefix("<svg") {
              width = parse_num(parse_attr(tag, "width"), 64.0).to_int()
              height = parse_num(parse_attr(tag, "height"), 64.0).to_int()
            } else if tag.has_prefix("<rect") {
              shapes.push(
                Rect(
                  x=parse_num(parse_attr(tag, "x"), 0.0),
                  y=parse_num(parse_attr(tag, "y"), 0.0),
                  w=parse_num(parse_attr(tag, "width"), 0.0),
                  h=parse_num(parse_attr(tag, "height"), 0.0),
                  fill=parse_color(parse_attr(tag, "fill"), black),
                ),
              )
            } else if tag.has_prefix("<circle") {
              shapes.push(
                Circle(
                  cx=parse_num(parse_attr(tag, "cx"), 0.0),
                  cy=parse_num(parse_attr(tag, "cy"), 0.0),
                  r=parse_num(parse_attr(tag, "r"), 0.0),
                  fill=parse_color(parse_attr(tag, "fill"), black),
                ),
              )
            } else if tag.has_prefix("<ellipse") {
              shapes.push(
                Ellipse(
                  cx=parse_num(parse_attr(tag, "cx"), 0.0),
                  cy=parse_num(parse_attr(tag, "cy"), 0.0),
                  rx=parse_num(parse_attr(tag, "rx"), 0.0),
                  ry=parse_num(parse_attr(tag, "ry"), 0.0),
                  fill=parse_color(parse_attr(tag, "fill"), black),
                ),
              )
            } else if tag.has_prefix("<line") {
              shapes.push(
                Line(
                  x1=parse_num(parse_attr(tag, "x1"), 0.0),
                  y1=parse_num(parse_attr(tag, "y1"), 0.0),
                  x2=parse_num(parse_attr(tag, "x2"), 0.0),
                  y2=parse_num(parse_attr(tag, "y2"), 0.0),
                  stroke=parse_color(parse_attr(tag, "stroke"), black),
                  width=parse_num(parse_attr(tag, "stroke-width"), 1.0),
                ),
              )
            }
            pos = open + rel_close + 1
          }
        }
      }
    }
  }
  if width <= 0 || height <= 0 {
    raise @raster.Unexpected(
      at=0,
      got="non-positive SVG dimensions",
      want="width > 0 and height > 0",
    )
  }
  { width, height, shapes, }
}
