// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Lightweight static SVG Tiny 1.2 AST.

///|
/// An RGBA8 fill or stroke color.
#derive(Eq, Debug)
pub(all) struct SvgColor {
  r : Int32
  g : Int32
  b : Int32
  a : Int32
}

///|
pub extend SvgColor with Eq::{equal, not_equal}

///|
pub extend SvgColor with Debug::{to_repr}

///|
/// Static geometric SVG primitives.
#derive(Eq, Debug)
pub(all) enum Shape {
  Rect(x~ : Double, y~ : Double, w~ : Double, h~ : Double, fill~ : SvgColor)
  Circle(cx~ : Double, cy~ : Double, r~ : Double, fill~ : SvgColor)
  Ellipse(
    cx~ : Double,
    cy~ : Double,
    rx~ : Double,
    ry~ : Double,
    fill~ : SvgColor,
  )
  Line(
    x1~ : Double,
    y1~ : Double,
    x2~ : Double,
    y2~ : Double,
    stroke~ : SvgColor,
    width~ : Double,
  )
}

///|
pub extend Shape with Eq::{equal, not_equal}

///|
pub extend Shape with Debug::{to_repr}

///|
/// A parsed static SVG document.
#derive(Eq, Debug)
pub(all) struct SvgDoc {
  width : Int32
  height : Int32
  shapes : Array[Shape]
}

///|
pub extend SvgDoc with Eq::{equal, not_equal}

///|
pub extend SvgDoc with Debug::{to_repr}
