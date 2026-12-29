// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// A reader over ASCII numbers, which is what the portable family is made of.
///
/// Kept separate from `Cursor` because the tokens are variable length and the
/// separators are three kinds of whitespace plus comments.
priv struct Reader {
  data : BytesView
  mut at : Int32
}

///|
fn Reader::new(data : BytesView) -> Reader {
  { data, at: 0, }
}

///|
/// Which of the seven formats this is.
fn Reader::magic(self : Reader) -> Int32 raise @raster.Refused {
  if self.data.length() < 2 || self.data[0].to_int() != 0x50 {
    raise @raster.Unknown(at=0, got=@raster.hex(self.data, 0, 8))
  }
  let kind = self.data[1].to_int() - 0x30
  if kind < 1 || kind > 7 {
    raise @raster.Unknown(at=0, got=@raster.hex(self.data, 0, 8))
  }
  self.at = 2
  kind
}

///|
/// The next run of non-space, non-comment bytes.
fn Reader::token(self : Reader) -> BytesView raise @raster.Refused {
  self.skip_space()
  let start = self.at
  while self.at < self.data.length() {
    let byte = self.data[self.at].to_int()
    if byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D {
      break
    }
    self.at = self.at + 1
  }
  if self.at == start {
    raise @raster.Truncated(at=start, want=1)
  }
  self.data[start:self.at]
}

///|
/// The next number, which must be one.
fn Reader::number(self : Reader) -> Int32 raise @raster.Refused {
  parse_number(self.token(), self.at)
}

///|
/// Everything that is left, past exactly one whitespace byte.
///
/// One, not as much as there is: a reader that skipped all of it would eat a
/// first sample that happens to be nought, which is a black corner and a file
/// that decodes one pixel short.
fn Reader::rest(self : Reader) -> BytesView raise @raster.Refused {
  if self.at >= self.data.length() {
    raise @raster.Truncated(at=self.at, want=1)
  }
  let byte = self.data[self.at].to_int()
  if byte != 0x20 && byte != 0x09 && byte != 0x0A && byte != 0x0D {
    raise @raster.Unexpected(
      at=self.at,
      got="more header",
      want="a single space before the samples",
    )
  }
  self.at = self.at + 1
  self.data.clamped_view(start=self.at, end=self.data.length())
}

///|
/// One line, without its terminator.
fn Reader::line(self : Reader) -> BytesView raise @raster.Refused {
  let start = self.at
  while self.at < self.data.length() {
    if self.data[self.at].to_int() == 0x0A {
      let text = self.data[start:self.at]
      self.at = self.at + 1
      return text
    }
    self.at = self.at + 1
  }
  raise @raster.Truncated(at=start, want=1)
}

///|
/// Past whitespace and comments.
fn Reader::skip_space(self : Reader) -> Unit {
  while self.at < self.data.length() {
    let byte = self.data[self.at].to_int()
    if byte == 0x23 {
      while self.at < self.data.length() && self.data[self.at].to_int() != 0x0A {
        self.at = self.at + 1
      }
    } else if byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D {
      self.at = self.at + 1
    } else {
      break
    }
  }
}

///|
fn parse_number(text : BytesView, at : Int32) -> Int32 raise @raster.Refused {
  if text.length() == 0 {
    raise @raster.Truncated(at~, want=1)
  }
  let mut value : Int64 = 0L
  for i in 0..<text.length() {
    let code = text[i].to_int()
    if code < 0x30 || code > 0x39 {
      raise @raster.Unexpected(
        at~,
        got="a token that is not a number",
        want="digits",
      )
    }
    value = value * 10L + (code - 0x30).to_int64()
    if value > 2_147_483_647L {
      raise @raster.Unexpected(
        at~,
        got="a number too large to keep",
        want="a 32-bit value",
      )
    }
  }
  value.to_int()
}

///|
/// A line without its trailing blanks.
fn trim(line : BytesView) -> BytesView {
  let mut start = 0
  let mut end = line.length()
  while start < end {
    let code = line[start].to_int()
    if code == 0x20 || code == 0x09 || code == 0x0D {
      start = start + 1
    } else {
      break
    }
  }
  while end > start {
    let code = line[end - 1].to_int()
    if code == 0x20 || code == 0x09 || code == 0x0D {
      end = end - 1
    } else {
      break
    }
  }
  line[start:end]
}

///|
/// The `index`th blank-separated field of a header line.
fn field(line : BytesView, index : Int32) -> BytesView {
  let mut start = 0
  let mut seen = 0
  let mut i = 0
  while i <= line.length() {
    let at_end = i == line.length()
    let blank = !at_end &&
      (line[i].to_int() == 0x20 || line[i].to_int() == 0x09)
    if at_end || blank {
      if i > start {
        if seen == index {
          return line[start:i]
        }
        seen = seen + 1
      }
      start = i + 1
    }
    i = i + 1
  }
  line.clamped_view(start=line.length(), end=line.length())
}
