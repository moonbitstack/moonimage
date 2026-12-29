// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "SVG parse, render, and encode round-trip" {
  let doc : @svg.SvgDoc = {
    width: 16,
    height: 16,
    shapes: [
      Rect(x=2.0, y=2.0, w=8.0, h=8.0, fill={ r: 255, g: 0, b: 0, a: 255, }),
      Circle(cx=10.0, cy=10.0, r=4.0, fill={ r: 0, g: 0, b: 255, a: 255, }),
    ],
  }
  let xml = @svg.encode_doc(doc)
  assert_true(@svg.is_svg(xml))
  let parsed = @svg.parse(xml)
  assert_eq(parsed.width, 16)
  assert_eq(parsed.height, 16)
  assert_eq(parsed.shapes.length(), 2)
  let img = @svg.decode(xml)
  assert_eq(img.pixel(4, 4).rgba8(), (255, 0, 0, 255))
  assert_eq(img.pixel(10, 10).rgba8(), (0, 0, 255, 255))
}
