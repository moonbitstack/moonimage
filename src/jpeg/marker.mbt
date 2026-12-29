// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
fn read_huffman(
  body : BytesView,
  dc_tables : Array[Huffman?],
  ac_tables : Array[Huffman?],
) -> Unit raise @raster.Refused {
  let mut position = 0
  while position < body.length() {
    let header = body[position].to_int()
    let kind = header >> 4
    let index = header & 0x0F
    position = position + 1
    if index > 3 {
      raise @raster.Unexpected(
        at=position,
        got="table \{index}",
        want="a table below four",
      )
    }
    if position + 16 > body.length() {
      raise @raster.Truncated(at=position, want=16)
    }
    let counts : Array[Int32] = []
    let mut total = 0
    for step in 0..<16 {
      let value = body[position + step].to_int()
      counts.push(value)
      total = total + value
    }
    position = position + 16
    if position + total > body.length() {
      raise @raster.Truncated(at=position, want=total)
    }
    let symbols : Array[Int32] = []
    for step in 0..<total {
      symbols.push(body[position + step].to_int())
    }
    position = position + total
    let table = { counts, symbols, }
    if kind == 0 {
      dc_tables[index] = Some(table)
    } else {
      ac_tables[index] = Some(table)
    }
  }
}

///|
fn read_scan(
  body : BytesView,
  components : Array[Component],
) -> Scan raise @raster.Refused {
  if body.length() < 4 {
    raise @raster.Truncated(at=0, want=4)
  }
  let count = body[0].to_int()
  if count == 0 || count > 4 || body.length() < 1 + count * 2 + 3 {
    raise @raster.Unexpected(
      at=0,
      got="a scan of \{count} components",
      want="one to four",
    )
  }
  let chosen : Array[ScanComponent] = []
  for index in 0..<count {
    let id = body[1 + index * 2].to_int()
    let tables = body[2 + index * 2].to_int()
    let mut found = -1
    for candidate in 0..<components.length() {
      if components[candidate].id == id {
        found = candidate
      }
    }
    if found < 0 {
      raise @raster.Unexpected(
        at=1 + index * 2,
        got="component \{id}",
        want="one the frame declared",
      )
    }
    chosen.push({ index: found, dc: (tables >> 4) & 0x0F, ac: tables & 0x0F, })
  }
  let at = 1 + count * 2
  {
    components: chosen,
    start: body[at].to_int(),
    end: body[at + 1].to_int(),
    high: (body[at + 2].to_int() >> 4) & 0x0F,
    low: body[at + 2].to_int() & 0x0F,
  }
}

///|
fn decode_scan(
  bytes : BytesView,
  start : Int32,
  scan : Scan,
  components : Array[Component],
  dc_tables : Array[Huffman?],
  ac_tables : Array[Huffman?],
  restart_interval : Int32,
  width : Int32,
  height : Int32,
  hmax : Int32,
  vmax : Int32,
) -> Unit raise @raster.Refused {
  let single = scan.components.length() == 1
  let mut total = 0
  let mut mcu_w = 0
  let mut mcu_h = 0
  if single {
    let component = components[scan.components[0].index]
    total = component.blocks_w * component.blocks_h
  } else {
    mcu_w = (width + 8 * hmax - 1) / (8 * hmax)
    mcu_h = (height + 8 * vmax - 1) / (8 * vmax)
    total = mcu_w * mcu_h
  }
  let reader = BitsReader::new(bytes, start)
  let state = ScanState::{ eob_run: 0, }
  let mut index = 0
  while index < total {
    if restart_interval > 0 && index > 0 && index % restart_interval == 0 {
      reader.restart()
      for component in components {
        component.predictor = 0
      }
    }
    if single {
      let chosen = scan.components[0]
      decode_block(
        reader,
        components,
        chosen.index,
        index,
        scan,
        dc_tables,
        ac_tables,
        chosen,
        state,
      )
    } else {
      let mcu_x = index % mcu_w
      let mcu_y = index / mcu_w
      for chosen in scan.components {
        let component = components[chosen.index]
        for v in 0..<component.v {
          for h in 0..<component.h {
            let bx = mcu_x * component.h + h
            let by = mcu_y * component.v + v
            if bx < component.blocks_w && by < component.blocks_h {
              decode_block(
                reader,
                components,
                chosen.index,
                by * component.blocks_w + bx,
                scan,
                dc_tables,
                ac_tables,
                chosen,
                state,
              )
            }
          }
        }
      }
    }
    index = index + 1
  }
  let _ = mcu_w
  let _ = mcu_h
}

///|
/// One block: the DC coefficient, then the run-length coded AC ones.
fn decode_block(
  reader : BitsReader,
  components : Array[Component],
  which : Int32,
  block : Int32,
  scan : Scan,
  dc_tables : Array[Huffman?],
  ac_tables : Array[Huffman?],
  chosen : ScanComponent,
  state : ScanState,
) -> Unit raise @raster.Refused {
  let component = components[which]
  let at = block * 64
  if scan.start == 0 {
    if scan.high == 0 {
      let table = match dc_tables[chosen.dc & 3] {
        Some(table) => table
        None =>
          raise @raster.Unexpected(
            at=reader.position,
            got="no DC table",
            want="one the scan names",
          )
      }
      let length = decode_symbol(reader, table)
      if length > 15 {
        raise @raster.Unexpected(
          at=reader.position,
          got="a DC length of \{length}",
          want="at most fifteen",
        )
      }
      let difference = if length == 0 {
        0
      } else {
        let value = reader.bits(length)
        if value < 1 << (length - 1) {
          value - (1 << length) + 1
        } else {
          value
        }
      }
      // The predictor lives on the component, not on this copy of it: a frame
      // codes every block as a difference from the one before.
      let predicted = components[which].predictor + difference
      components[which].predictor = predicted
      component.coeffs[at] = predicted * (1 << scan.low)
    } else if reader.bit() == 1 {
      component.coeffs[at] = component.coeffs[at] | (1 << scan.low)
    }
  }
  if scan.end == 0 {
    return
  }
  let table = match ac_tables[chosen.ac & 3] {
    Some(table) => table
    None =>
      raise @raster.Unexpected(
        at=reader.position,
        got="no AC table",
        want="one the scan names",
      )
  }
  if scan.high == 0 {
    if state.eob_run > 0 {
      // The whole block was covered by an end-of-band run started earlier.
      state.eob_run = state.eob_run - 1
      return
    }
    // Coefficient zero is the DC one, which was read above: the run lengths
    // count from the first AC coefficient.
    let mut k = if scan.start == 0 { 1 } else { scan.start }
    while k <= scan.end {
      let symbol = decode_symbol(reader, table)
      let run = (symbol >> 4) & 0x0F
      let size = symbol & 0x0F
      if size == 0 {
        if run == 15 {
          k = k + 16
          continue
        }
        // An end-of-band code, which also says how many blocks follow empty.
        state.eob_run = (1 << run) - 1
        if run > 0 {
          state.eob_run = state.eob_run + reader.bits(run)
        }
        break
      }
      k = k + run
      if k > scan.end {
        break
      }
      let value = reader.bits(size)
      let signed = if value < 1 << (size - 1) {
        value - (1 << size) + 1
      } else {
        value
      }
      component.coeffs[at + zigzag(k)] = signed * (1 << scan.low)
      k = k + 1
    }
  } else {
    refine_ac(reader, component, at, scan, table, state)
  }
}

///|
/// The refinement pass: every coefficient already sent receives one bit, and new
/// ones appear only where the run says the next non-zero is.
fn refine_ac(
  reader : BitsReader,
  component : Component,
  at : Int32,
  scan : Scan,
  table : Huffman,
  state : ScanState,
) -> Unit raise @raster.Refused {
  let delta = 1 << scan.low
  let mut k = scan.start
  if state.eob_run > 0 {
    while k <= scan.end {
      let index = at + zigzag(k)
      if component.coeffs[index] != 0 {
        refine_bit(reader, component, index, delta)
      }
      k = k + 1
    }
    state.eob_run = state.eob_run - 1
    return
  }
  while k <= scan.end {
    let mut run = 0
    let mut value = 0
    let mut have_value = false
    if state.eob_run == 0 {
      let symbol = decode_symbol(reader, table)
      run = (symbol >> 4) & 0x0F
      let size = symbol & 0x0F
      if size != 0 {
        if size != 1 {
          raise @raster.Unexpected(
            at=reader.position,
            got="a refinement of \{size} bits",
            want="one bit",
          )
        }
        value = if reader.bit() == 1 { delta } else { -delta }
        have_value = true
      } else if run != 15 {
        state.eob_run = (1 << run) - 1
        if run > 0 {
          state.eob_run = state.eob_run + reader.bits(run)
        }
        while k <= scan.end {
          let index = at + zigzag(k)
          if component.coeffs[index] != 0 {
            refine_bit(reader, component, index, delta)
          }
          k = k + 1
        }
        return
      }
    }
    // Walk the run, refining the non-zero coefficients it passes over.
    while k <= scan.end {
      let index = at + zigzag(k)
      if component.coeffs[index] != 0 {
        refine_bit(reader, component, index, delta)
      } else if run == 0 {
        break
      } else {
        run = run - 1
      }
      k = k + 1
    }
    if have_value && k <= scan.end {
      component.coeffs[at + zigzag(k)] = value
      k = k + 1
    }
  }
}
