// `/_next/image` without an encoder: the build pre-generates every variant
// with Next.js's own settings (tools/image-variants.mjs); this module reads
// that manifest, applies Next.js's request validation and picks the variant
// for the request's `Accept` header.
import "uno:list" as list
import "uno:string" as string
import "uno:int" as int
import "uno:schema" as schema
import { type Schema } from "uno:schema"
import "uno:json" as json
import { type Codec } from "uno:codec"
import { type DecodeError, Keep, Drop } from "uno:core"
import "file:./text.uno" as text
import { HasPrefix, NoPrefix } from "file:./text.uno"
import "file:./urlencoded.uno" as urlencoded
import { type Pair } from "file:./urlencoded.uno"

/// One encoded file of a variant.
export type Encoding = Encoding(path: String, contentType: String, bytes: Int, etag: String)

/// AVIF, WebP and the source format (PNG) of one width.
export type Encodings = Encodings(avif: Encoding, webp: Encoding, png: Encoding)

export type Variant = Variant(width: Int, encodings: Encodings)

type Generator = Generator(sharp: String, vips: String)

export type ImageEntry = ImageEntry(file: String, sourceSha256: String, sourceBytes: Int, width: Int, height: Int, variants: List<Variant>)

export type Variants = Variants(
  format: String,
  generator: Generator,
  quality: Int,
  widths: List<Int>,
  formats: List<String>,
  images: List<ImageEntry>,
)

let encodingSchema: Schema<Encoding> = schema.shape({
  path: schema.required(values: schema.string),
  contentType: schema.required(values: schema.string),
  bytes: schema.required(values: schema.int),
  etag: schema.required(values: schema.string),
})

let encodingsSchema: Schema<Encodings> = schema.shape({
  avif: schema.required(values: encodingSchema),
  webp: schema.required(values: encodingSchema),
  png: schema.required(values: encodingSchema),
})

let variantSchema: Schema<Variant> = schema.shape({
  width: schema.required(values: schema.int),
  encodings: schema.required(values: encodingsSchema),
})

let generatorSchema: Schema<Generator> = schema.shape({
  sharp: schema.required(values: schema.string),
  vips: schema.required(values: schema.string),
})

let imageEntrySchema: Schema<ImageEntry> = schema.shape({
  file: schema.required(values: schema.string),
  sourceSha256: schema.required(values: schema.string),
  sourceBytes: schema.required(values: schema.int),
  width: schema.required(values: schema.int),
  height: schema.required(values: schema.int),
  variants: schema.required(values: schema.list(of: variantSchema)),
})

let variantsWire: Schema<Variants> = schema.shape({
  format: schema.required(values: schema.string),
  generator: schema.required(values: generatorSchema),
  quality: schema.required(values: schema.int),
  widths: schema.required(values: schema.list(of: schema.int)),
  formats: schema.required(values: schema.list(of: schema.string)),
  images: schema.required(values: schema.list(of: imageEntrySchema)),
})

// The manifest must describe exactly the configuration served below.
let manifestSchema: Schema<Variants> = schema.transform(from: variantsWire, decode: checkManifest, encode: (value: Variants) => value)

function checkManifest(value: Variants): Result<Variants, DecodeError> {
  if (value.format != "uno-commerce-image-variants-v1") {
    return Err(schema.decodeError(path: "format", message: "unsupported image variant manifest format"))
  }
  if (value.quality != quality || value.widths != allowedWidths || value.formats != ["avif", "webp", "png"]) {
    return Err(schema.decodeError(path: "", message: "the variants were generated for another configuration (quality 75, Next.js default widths, avif/webp/png)"))
  }
  if (value.generator != Generator(sharp: "0.34.5", vips: "8.17.3")) {
    return Err(schema.decodeError(path: "generator", message: "the variants must be encoded by sharp 0.34.5 / libvips 8.17.3, the encoder of the reference app"))
  }
  return Ok(value)
}

export let manifestCodec: Codec<String, Variants> = json.codec(using: manifestSchema)

// Next.js defaults: `deviceSizes` then `imageSizes`, and `qualities: [75]`.
let allowedWidths: List<Int> = [640, 750, 828, 1080, 1200, 1920, 2048, 3840, 32, 48, 64, 96, 128, 256, 384]
let quality: Int = 75

/// The manifest entry of a fixture image (its recorded source facts).
export function entry(manifest: Variants, file: String): Option<ImageEntry> {
  return entryFor(manifest: manifest, file: file)
}

function entryFor(manifest: Variants, file: String): Option<ImageEntry> {
  return list.head(of: list.filter(over: manifest.images, where: (entry: ImageEntry) => entry.file == file ? Keep : Drop))
}

export function lookup(manifest: Variants, file: String, width: Int): Option<Variant> {
  return match entryFor(manifest: manifest, file: file) {
    None => None,
    Some(found) => list.head(of: list.filter(over: found.variants, where: (variant: Variant) => variant.width == width ? Keep : Drop)),
  }
}

/// A validated request: the fixture file and an allowed width.
export type Wanted = Wanted(file: String, width: Int)

export type ImageProblem = ImageProblem(message: String)

/// `ImageOptimizerCache.validateParams` for this app's configuration.
export function validate(params: List<Pair>): Result<Wanted, ImageProblem> {
  let url = try single(params: params, name: "url", required: "\"url\" parameter is required", array: "\"url\" parameter cannot be an array")
  if (string.length(of: url) > 3072) {
    return Err(ImageProblem(message: "\"url\" parameter is too long"))
  }
  if (text.stripPrefix(of: url, prefix: "//") != NoPrefix) {
    return Err(ImageProblem(message: "\"url\" parameter cannot be a protocol-relative URL (//)"))
  }
  let file = try localFile(url: url)
  let widthText = try single(params: params, name: "w", required: "\"w\" parameter (width) is required", array: "\"w\" parameter (width) cannot be an array")
  if (digitsOnly(value: widthText) == NotDigits) {
    return Err(ImageProblem(message: "\"w\" parameter (width) must be an integer greater than 0"))
  }
  let qualityText = try single(params: params, name: "q", required: "\"q\" parameter (quality) is required", array: "\"q\" parameter (quality) cannot be an array")
  if (digitsOnly(value: qualityText) == NotDigits) {
    return Err(ImageProblem(message: "\"q\" parameter (quality) must be an integer between 1 and 100"))
  }
  let width = match text.parseInteger(of: widthText) | Some(value) => value | None => 0
  if (width <= 0) {
    return Err(ImageProblem(message: "\"w\" parameter (width) must be an integer greater than 0"))
  }
  if (list.find(in: allowedWidths, item: width) == None) {
    return Err(ImageProblem(message: "\"w\" parameter (width) of " + int.toString(of: width) + " is not allowed"))
  }
  let requested = match text.parseInteger(of: qualityText) | Some(value) => value | None => 0
  if (requested < 1 || requested > 100) {
    return Err(ImageProblem(message: "\"q\" parameter (quality) must be an integer between 1 and 100"))
  }
  if (requested != quality) {
    return Err(ImageProblem(message: "\"q\" parameter (quality) of " + qualityText + " is not allowed"))
  }
  return Ok(Wanted(file: file, width: width))
}

function single(params: List<Pair>, name: String, required: String, array: String): Result<String, ImageProblem> {
  return match urlencoded.allValues(pairs: params, name: name) {
    [] => Err(ImageProblem(message: required)),
    [only] => only == "" ? Err(ImageProblem(message: required)) : Ok(only),
    _ => Err(ImageProblem(message: array)),
  }
}

// `localPatterns: [{ pathname: "/catalog/images/**", search: "" }]`: a local
// URL without a query under /catalog/images/. Absolute URLs match no remote
// pattern. Only a direct fixture file can name a pre-generated variant.
function localFile(url: String): Result<String, ImageProblem> {
  return match text.stripPrefix(of: url, prefix: "/") {
    NoPrefix => Err(ImageProblem(message: string.contains(of: url, substring: ":") ? "\"url\" parameter is not allowed" : "\"url\" parameter is invalid")),
    HasPrefix(_) => {
      if (string.contains(of: url, substring: "/_next/image")) {
        produce Err(ImageProblem(message: "\"url\" parameter cannot be recursive"))
      }
      if (string.contains(of: url, substring: "?") || string.contains(of: url, substring: "#")) {
        produce Err(ImageProblem(message: "\"url\" parameter is not allowed"))
      }
      produce match text.stripPrefix(of: url, prefix: "/catalog/images/") {
        NoPrefix => Err(ImageProblem(message: "\"url\" parameter is not allowed")),
        HasPrefix(rest) => rest == "" ? Err(ImageProblem(message: "\"url\" parameter is not allowed")) : Ok(rest),
      }
    },
  }
}

type Digits = | AllDigits | NotDigits

// `/^[0-9]+$/`
function digitsOnly(value: String): Digits {
  let length = string.length(of: value)
  return length > 0 && countDigits(value: value, at: 0, found: 0) == length ? AllDigits : NotDigits
}

function countDigits(value: String, at: Int, found: Int): Int {
  if (at >= string.length(of: value)) {
    return found
  }
  let next = match at + 1 | Ok(index) => index | Err(_) => panic("bounded index")
  let digit = string.slice(of: value, from: at, to: next)
  return countDigits(value: value, at: next, found: string.contains(of: "0123456789", substring: digit) ? match found + 1 | Ok(count) => count | Err(_) => panic("bounded count") : found)
}

/// `getSupportedMimeType(["image/avif", "image/webp"], accept)`: the
/// preferred format the client names explicitly with a non-zero quality;
/// otherwise the source format (PNG).
export function negotiate(variant: Variant, accept: Option<String>): Encoding {
  let ranges = match accept | None => [] | Some(value) => mediaRanges(header: value)
  let avif = qualityOf(ranges: ranges, mediaType: "image/avif")
  let webp = qualityOf(ranges: ranges, mediaType: "image/webp")
  if (avif > 0 && avif >= webp) {
    return variant.encodings.avif
  }
  if (webp > 0) {
    return variant.encodings.webp
  }
  return variant.encodings.png
}

type MediaRange = MediaRange(mediaType: String, weight: Int)

// Weights in thousandths (`q=0.8` is 800); absent `q` is 1000.
function mediaRanges(header: String): List<MediaRange> {
  return list.map(over: text.split(of: header, separator: ","), transform: (part: String) => {
    let pieces = list.map(over: text.split(of: part, separator: ";"), transform: (piece: String) => trim(value: piece))
    produce match pieces {
      [] => MediaRange(mediaType: "", weight: 0),
      [mediaType, ...parameters] => MediaRange(mediaType: text.toLowerCase(of: mediaType), weight: list.fold(over: parameters, from: 1000, with: (weight: Int, parameter: String) => match text.stripPrefix(of: parameter, prefix: "q=") {
        HasPrefix(value) => thousandths(value: value),
        NoPrefix => weight,
      })),
    }
  })
}

function qualityOf(ranges: List<MediaRange>, mediaType: String): Int {
  return list.fold(over: ranges, from: 0, with: (best: Int, range: MediaRange) => range.mediaType == mediaType && range.weight > best ? range.weight : best)
}

function thousandths(value: String): Int {
  return match text.split(of: value, separator: ".") {
    [whole] => match text.parseInteger(of: whole) | Some(number) => number >= 1 ? 1000 : 0 | None => 0,
    [whole, fraction] => {
      let padded = string.slice(of: fraction + "000", from: 0, to: 3)
      let wholePart = match text.parseInteger(of: whole) | Some(number) => number | None => 0
      produce wholePart >= 1 ? 1000 : match text.parseInteger(of: padded) | Some(number) => number | None => 0
    },
    _ => 0,
  }
}

function trim(value: String): String {
  return text.trim(of: value)
}

/// `Content-Disposition` file name: the source stem with the served type's
/// extension.
export function downloadName(file: String, encoding: Encoding): String {
  let stem = string.slice(of: file, from: 0, to: match string.length(of: file) - 4 | Ok(value) => value | Err(_) => 0)
  let extension = match encoding.contentType {
    "image/avif" => "avif",
    "image/webp" => "webp",
    _ => "png",
  }
  return stem + "." + extension
}
