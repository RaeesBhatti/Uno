// pkg:web/script_state -- portable framing for arbitrary codec text in HTML scripts.
// This module is optional: ordinary codecs remain format-neutral. Both SSR
// writers and browser readers use these same Uno functions, with no host codec.

import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:string" as string
import "uno:u8" as u8
import "uno:text/builder" as textBuilder
import { type =Builder, Appended, LimitExceeded } from "uno:text/builder"
import { type EncodeError, EncodeError, type DecodeError, DecodeError } from "uno:core"

let prefix: String = "uno-state-v1:"
let prefixBytes: Int = string.utf8ByteLength(of: prefix)
let maximumBuilderBytes: Int = 9007199254740990

/// Frame ANY codec text, including empty text, without changing its meaning.
/// '<' cannot enter the HTML script tokenizer. '%' makes the escape alphabet
/// unambiguous; NUL and CR are escaped because HTML otherwise changes them.
export function encode(of: String): Result<String, EncodeError> {
  let input = bytes.fromUtf8(of: of)
  let length = bytes.length(of: input)
  let expanded = try match length * 3 {
    Ok(value) => Ok(value),
    Err(_) => Err(EncodeError(path: "script-state", message: "script state size overflow")),
  }
  let maximum = try match expanded + prefixBytes {
    Ok(value) => Ok(value),
    Err(_) => Err(EncodeError(path: "script-state", message: "script state size overflow")),
  }
  if (maximum > maximumBuilderBytes) {
    return Err(EncodeError(path: "script-state", message: "script state exceeds text builder size"))
  }
  let =builder = textBuilder.create(maximumBytes: maximum, firstAllocationBytes: 64)
  return match textBuilder.appendSlice(builder: builder, source: prefix, from: 0, to: prefixBytes) {
    LimitExceeded(=owner) => {
      textBuilder.discard(builder: owner)
      produce Err(EncodeError(path: "script-state", message: "script state prefix exceeds output bound"))
    },
    Appended(=next) => encodeRest(input: input, at: 0, end: length, builder: next),
  }
}

function encodeRest(input: Bytes, at: Int, end: Int, builder: =Builder): Result<String, EncodeError> {
  if (at == end) {
    return match textBuilder.finish(builder: builder) {
      Ok(text) => Ok(text),
      Err(_) => Err(EncodeError(path: "script-state", message: "script state is not UTF-8")),
    }
  }
  let byte = byteAt(input: input, at: at)
  let =appended = if (byte == 60) {
    produce textBuilder.appendSlice(builder: builder, source: "%3c", from: 0, to: 3)
  } else if (byte == 37) {
    produce textBuilder.appendSlice(builder: builder, source: "%25", from: 0, to: 3)
  } else if (byte == 0) {
    produce textBuilder.appendSlice(builder: builder, source: "%00", from: 0, to: 3)
  } else if (byte == 13) {
    produce textBuilder.appendSlice(builder: builder, source: "%0d", from: 0, to: 3)
  } else {
    produce textBuilder.appendByte(builder: builder, byte: u8.fromIntWrapping(of: byte))
  }
  return match appended {
    LimitExceeded(=owner) => {
      textBuilder.discard(builder: owner)
      produce Err(EncodeError(path: "script-state", message: "script state exceeds derived output bound"))
    },
    Appended(=next) => encodeRest(input: input, at: advance(of: at, by: 1), end: end, builder: next),
  }
}

/// Accept only the canonical v1 frame: no legacy/raw text, raw '<', NUL, CR,
/// uppercase escapes, generic percent decoding, or incomplete escape sequences.
export function decode(of: String): Result<String, DecodeError> {
  let input = bytes.fromUtf8(of: of)
  let length = bytes.length(of: input)
  if (length < prefixBytes || string.slice(of: of, from: 0, to: prefixBytes) != prefix) {
    return Err(DecodeError(path: "script-state", message: "expected uno-state-v1: prefix"))
  }
  if (length > maximumBuilderBytes) {
    return Err(DecodeError(path: "script-state", message: "script state exceeds text builder size"))
  }
  let maximum = try match length - prefixBytes {
    Ok(value) => Ok(value),
    Err(_) => Err(DecodeError(path: "script-state", message: "script state size overflow")),
  }
  return decodeRest(
    input: input,
    at: prefixBytes,
    end: length,
    builder: textBuilder.create(maximumBytes: maximum, firstAllocationBytes: 64),
  )
}

function decodeRest(input: Bytes, at: Int, end: Int, builder: =Builder): Result<String, DecodeError> {
  if (at == end) {
    return match textBuilder.finish(builder: builder) {
      Ok(text) => Ok(text),
      Err(_) => Err(DecodeError(path: "script-state", message: "script state is not UTF-8")),
    }
  }
  let byte = byteAt(input: input, at: at)
  if (byte == 60 || byte == 0 || byte == 13) {
    textBuilder.discard(builder: builder)
    return Err(DecodeError(path: "script-state", message: "unescaped HTML-sensitive script state byte"))
  }
  let remaining = match end - at {
    Ok(value) => value,
    Err(_) => end,
  }
  if (byte == 37 && remaining < 3) {
    textBuilder.discard(builder: builder)
    return Err(DecodeError(path: "script-state", message: "truncated script state escape"))
  }
  let decoded: Result<Int, DecodeError> = if (byte != 37) {
    produce Ok(byte)
  } else {
    let high = byteAt(input: input, at: advance(of: at, by: 1))
    let low = byteAt(input: input, at: advance(of: at, by: 2))
    if (high == 51 && low == 99) {
      produce Ok(60)
    } else if (high == 50 && low == 53) {
      produce Ok(37)
    } else if (high == 48 && low == 48) {
      produce Ok(0)
    } else if (high == 48 && low == 100) {
      produce Ok(13)
    } else {
      produce Err(DecodeError(path: "script-state", message: "invalid script state escape"))
    }
  }
  return match decoded {
    Err(error) => {
      textBuilder.discard(builder: builder)
      produce Err(error)
    },
    Ok(value) => match textBuilder.appendByte(builder: builder, byte: u8.fromIntWrapping(of: value)) {
      LimitExceeded(=owner) => {
        textBuilder.discard(builder: owner)
        produce Err(DecodeError(path: "script-state", message: "script state exceeds derived output bound"))
      },
      Appended(=next) => decodeRest(
        input: input,
        at: advance(of: at, by: if (byte == 37) { produce 3 } else { produce 1 }),
        end: end,
        builder: next,
      ),
    },
  }
}

function byteAt(input: Bytes, at: Int): Int {
  return match bytes.readU8(of: input, at: at) {
    Ok(value) => value,
    Err(_) => 0,
  }
}

function advance(of: Int, by: Int): Int {
  return match of + by {
    Ok(value) => value,
    Err(_) => of,
  }
}
