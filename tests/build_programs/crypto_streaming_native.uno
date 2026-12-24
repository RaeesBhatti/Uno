import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:crypto" as crypto
import {
  type =Aes256GcmOpener,
  type =Aes256GcmSealer,
  type =HmacSha256,
  type =Sha1Hasher,
  type =Sha256Hasher,
  type Aes256GcmKey,
  type CryptoError,
  CryptoError,
  type GcmNonce,
  Aes256GcmOpenedChunk,
  Aes256GcmOpenFailed,
  Aes256GcmSealedChunk,
  Aes256GcmSealFailed,
} from "uno:crypto"
import "uno:list" as list
import "uno:string"
import "posix:env" as env
import "posix:io"
import "uno:log"

type TestFailure = TestFailure(message: String)

// Streaming SHA-1, SHA-256, HMAC-SHA-256 and AES-256-GCM against Node
// node:crypto vectors (createHash/createHmac/createCipheriv over the same
// generated inputs), the one-shot uno:crypto APIs, and explicit abort and
// authentication-failure paths. Exit status is the number of failed checks.
// Hosts without libcrypto exercise the portable digest kernels; set
// CRYPTO_STREAMING_SKIP_LARGE=1 there to skip the 70 MiB streams and
// CRYPTO_STREAMING_SKIP_GCM=1 because AES-GCM streaming requires libcrypto.

type Oracle = Oracle(name: String, hex: String)
type NamedBytes = NamedBytes(name: String, value: Bytes)

let oracles: List<Oracle> = [
  Oracle(name: "sha1.empty", hex: "da39a3ee5e6b4b0d3255bfef95601890afd80709"),
  Oracle(name: "sha256.empty", hex: "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
  Oracle(name: "hmac.none.empty", hex: "b613679a0814d9ec772f95d778c35fc5ff1697c493715653c6c712144292c5ad"),
  Oracle(name: "hmac.short.empty", hex: "5d5d139563c95b5967b9bd9a8c9b233a9dedb45072794cd232dc1b74832607d0"),
  Oracle(name: "hmac.nul.empty", hex: "baafaeb488bb08400d215ebca2c9b5022994a40cc7754cda868210be62054281"),
  Oracle(name: "hmac.block.empty", hex: "83026a325aaee70e36cfe607536aa1054104ad1077c36134810d4ccded1ccd3b"),
  Oracle(name: "hmac.long.empty", hex: "41f1c4cc3107cd5b8d92460f61032902bfdb06484eef17e861b83a5012d3b7f3"),
  Oracle(name: "hmac.huge.empty", hex: "47a142da3b89afbc7d1874361f240372087fea145e38cee5db723e93da98a12b"),
  Oracle(name: "sha1.abc", hex: "a9993e364706816aba3e25717850c26c9cd0d89d"),
  Oracle(name: "sha256.abc", hex: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
  Oracle(name: "hmac.none.abc", hex: "fd7adb152c05ef80dccf50a1fa4c05d5a3ec6da95575fc312ae7c5d091836351"),
  Oracle(name: "hmac.short.abc", hex: "9c196e32dc0175f86f4b1cb89289d6619de6bee699e4c378e68309ed97a1a6ab"),
  Oracle(name: "hmac.nul.abc", hex: "a1cec5073c00595705c362e7671f229b5d7b1efe6c7cf2e6437712d7845b9ae3"),
  Oracle(name: "hmac.block.abc", hex: "ae0c0e4a2340cf50185eb46aaa8723f4769153661612e212fb0d1fa3170c6202"),
  Oracle(name: "hmac.long.abc", hex: "ed378e5dfa30dc98814ba09b2e610d9b6af66054922ceef9480da094a3f11b2d"),
  Oracle(name: "hmac.huge.abc", hex: "a88ee2240d3ba44e43d44e21dd4bdeb7593b087edc4dbc84cd08d01b2cdb5d58"),
  Oracle(name: "sha1.nul", hex: "455136c42206dfd997c19b42f7b19c1757018ba8"),
  Oracle(name: "sha256.nul", hex: "bf4571113cd8c2262425e5bc5c38ace8909f4215569f49ad115f87445d596d02"),
  Oracle(name: "hmac.none.nul", hex: "4a6293cc0aa6b5df820457f61f583d6b62ed0b68247a232fd17fcd1aee178bb5"),
  Oracle(name: "hmac.short.nul", hex: "1b1a02f60d7b27ae07243f7fd51f7161d177eeb1ffaaa5e0f3c52e4c37656924"),
  Oracle(name: "hmac.nul.nul", hex: "9c53cfddb8e1aabe78007d8abc96dc52d7c4ae33aed85a715552712d0f64fb75"),
  Oracle(name: "hmac.block.nul", hex: "8cc5159190396f5afba33fdf223b0e0b799840db6a0f3de424f1b29fa912cb41"),
  Oracle(name: "hmac.long.nul", hex: "fdcd70fb75bd813fccf19403be2f26dd69991322f034b8d1a71262f762e14525"),
  Oracle(name: "hmac.huge.nul", hex: "26993936a6ae37b93bb6adc8532c160671cb6b951eb35f9544534c7054b8982e"),
  Oracle(name: "sha1.block", hex: "bede92be29c3874e1b54ddc77988d606fc857a8e"),
  Oracle(name: "sha256.block", hex: "39e3d7b6b5d075d37d053ad89b24b41bef4f3c29760c84447cab3f3be1882241"),
  Oracle(name: "hmac.none.block", hex: "3bee6947db78828489afa4af1a3638897419f73ecc39c4a51c89cbfb29ee3647"),
  Oracle(name: "hmac.short.block", hex: "7df726116d4e5d0f53fcab8186781d72e963258f02c648f0f0700f56cf6143fb"),
  Oracle(name: "hmac.nul.block", hex: "8b370cb6a9c59b34a7fe1cbce31e190f4dcfa91284dd1e0d628d4c1f4f4e7d2e"),
  Oracle(name: "hmac.block.block", hex: "d470fa9a3310b3c3a4f6f0bae84d518cbd09c8d520a0d8d60a7e83cb4d42fdfc"),
  Oracle(name: "hmac.long.block", hex: "b1799afa0861ad1582342d0b52e2b3ff2330c6a02c7c22dcda1428104bdc72a2"),
  Oracle(name: "hmac.huge.block", hex: "888873c616ab008a5e400e25fcce835130e08f6ae16938d0c9361d6b1234c410"),
  Oracle(name: "sha1.small", hex: "4231a8a50a10fa9758db8ec71fdef855b751048a"),
  Oracle(name: "sha256.small", hex: "1e9bc38cbf860b9ec31918b065f9b52476c549a782e0e7990bed8ce3868d2371"),
  Oracle(name: "hmac.none.small", hex: "96e24c10cfc7bdb20961a92f2410c987c49132c7f37e28e0754c8e2ab4155b49"),
  Oracle(name: "hmac.short.small", hex: "30b7fb8eeeae6f980a87bdb8d037fb5cb3b9c86faabefcd72e27f00f0d96ff66"),
  Oracle(name: "hmac.nul.small", hex: "beda6384096459785632f5e3678161f4d4dba4c985054e71d2813a37a0c576b8"),
  Oracle(name: "hmac.block.small", hex: "a8ccd8cd077b479a8cba16cc7ea03c0d12dc078dc41ef135759c753646b77eb9"),
  Oracle(name: "hmac.long.small", hex: "5d8a343b9f8d3008c7ee7995292c2ba8b6c297cceb87383541478e49386812e6"),
  Oracle(name: "hmac.huge.small", hex: "f260ff11b5a03e13da5b892afd02de679d5bcdab37e54c0369b81db6f4e043c6"),
  Oracle(name: "sha1.medium", hex: "6c230f475fe8f1a43020fea87ddab2933a0f83f9"),
  Oracle(name: "sha256.medium", hex: "aaa1137a572394ab285096ae86aa5e48fac554adfe277fe868729e38f469329d"),
  Oracle(name: "hmac.none.medium", hex: "e8ebe964c8bda205de03578a2d35984494dbd398523fbb65e4a33c004adc1d0d"),
  Oracle(name: "hmac.short.medium", hex: "3cfc6449602ed669ba2a51d460b963842b1902bbcd048eff6c97da524831a20b"),
  Oracle(name: "hmac.nul.medium", hex: "19a5f1de06c08d04e74773c40f3b595e8c32b1f018490bbdca894977cffa8372"),
  Oracle(name: "hmac.block.medium", hex: "695853e4328a88919507a51018e3137c6e369b320213eb8651ad90c727b55670"),
  Oracle(name: "hmac.long.medium", hex: "cbb2b93091cfa300a2d4fd1d0f05b71052e17f7653643f1e58085b33f282fbad"),
  Oracle(name: "hmac.huge.medium", hex: "2eda53d71753c9ac1556599915fb6ed1180da37df41fd30bfc885d47f0df0410"),
  Oracle(name: "sha256.70mib", hex: "690c3fefd3516670d2fb7943a70177af47b5f59d411c1e3864ea4d40ad21d570"),
  Oracle(name: "hmac.70mib", hex: "9d09149624d04636051ac8002a26ea206cf1ed022291630688a8318f464683c3"),
  Oracle(name: "gcm.empty.tag", hex: "a2de69a6fa43f39f19c33762848da7a4"),
  Oracle(name: "gcm.empty.sealed256", hex: "1ab365026b19b6e3349fe8e03b07335b4b015dc8551926696238c956827a30b7"),
  Oracle(name: "gcm.aadOnly.tag", hex: "fbf03157a2ebc8b5a82faa0b0b634da9"),
  Oracle(name: "gcm.aadOnly.sealed256", hex: "9c5470ee3722469e01050e803b6f3def7316ca321343d9af52c8f085a9bb61c9"),
  Oracle(name: "gcm.small.tag", hex: "b34b231731e3c7c820b87faa05a96c17"),
  Oracle(name: "gcm.small.sealed256", hex: "93f9c011691e7a225981d27b4c7248163f4d5b41969ae4e86cf1b79f3f043761"),
  Oracle(name: "gcm.medium.tag", hex: "35a677ddf6811250f6e7d9d8321e099e"),
  Oracle(name: "gcm.medium.sealed256", hex: "c3c4e96736c18620acb67bfd37c131e84fa33382b9dfd4647a92367f25ad0d78"),
]

function oracle(name: String): Result<String, TestFailure> {
  return lookup(entries: oracles, name: name)
}

function lookup(entries: List<Oracle>, name: String): Result<String, TestFailure> {
  return Ok(match entries {
    [] => try Err(TestFailure(message: "missing streaming oracle " + name)),
    [entry, ...rest] => if (entry.name == name) {
      produce entry.hex
    } else {
      produce try lookup(entries: rest, name: name)
    },
  })
}

function add(left: Int, right: Int): Int {
  return match left + right | Ok(value) => value | Err(_) => left
}

function sub(left: Int, right: Int): Int {
  return match left - right | Ok(value) => value | Err(_) => left
}

// value[i] = (i * multiplier + offset) mod 256, which includes NUL bytes.
function pattern(count: Int, multiplier: Int, offset: Int): Bytes {
  return bytes.u8List(of: patternList(
    at: sub(left: count, right: 1),
    multiplier: multiplier,
    offset: offset,
    acc: [],
  ))
}

function patternList(at: Int, multiplier: Int, offset: Int, acc: List<Int>): List<Int> {
  if (at < 0) {
    return acc
  }
  let product = match at * multiplier | Ok(value) => value | Err(_) => at
  let value = match add(left: product, right: offset) % 256 | Ok(found) => found | Err(_) => 0
  return patternList(
    at: sub(left: at, right: 1),
    multiplier: multiplier,
    offset: offset,
    acc: list.prepend(item: value, onto: acc),
  )
}

function doubled(of: Bytes, times: Int): Bytes {
  return if (times == 0) {
    produce of
  } else {
    produce doubled(of: bytes.concat(left: of, right: of), times: sub(left: times, right: 1))
  }
}

// Mode 0 feeds the whole input, mode 1 one byte at a time, and mode 2 cycles
// through 1, 7, 63, 64, 65, 1024 and 65536-byte chunks.
function chunkEnd(at: Int, length: Int, step: Int, mode: Int): Int {
  let size = match mode {
    0 => length,
    1 => 1,
    _ => match step % 7 | Ok(index) => match index {
      0 => 1, 1 => 7, 2 => 63, 3 => 64, 4 => 65, 5 => 1024, _ => 65536,
    } | Err(_) => 1,
  }
  let end = add(left: at, right: size)
  return if (end > length) { produce length } else { produce end }
}

function feedSha256(hasher: =Sha256Hasher, data: Bytes, at: Int, step: Int, mode: Int): =Sha256Hasher {
  let length = bytes.length(of: data)
  if (at >= length) {
    return hasher
  }
  let end = chunkEnd(at: at, length: length, step: step, mode: mode)
  return feedSha256(
    hasher: crypto.sha256Update(hasher: hasher, chunk: bytes.slice(of: data, from: at, to: end)),
    data: data,
    at: end,
    step: add(left: step, right: 1),
    mode: mode,
  )
}

function feedSha1(hasher: =Sha1Hasher, data: Bytes, at: Int, step: Int, mode: Int): =Sha1Hasher {
  let length = bytes.length(of: data)
  if (at >= length) {
    return hasher
  }
  let end = chunkEnd(at: at, length: length, step: step, mode: mode)
  return feedSha1(
    hasher: crypto.sha1Update(hasher: hasher, chunk: bytes.slice(of: data, from: at, to: end)),
    data: data,
    at: end,
    step: add(left: step, right: 1),
    mode: mode,
  )
}

function feedHmac(mac: =HmacSha256, data: Bytes, at: Int, step: Int, mode: Int): =HmacSha256 {
  let length = bytes.length(of: data)
  if (at >= length) {
    return mac
  }
  let end = chunkEnd(at: at, length: length, step: step, mode: mode)
  return feedHmac(
    mac: crypto.hmacSha256Update(mac: mac, chunk: bytes.slice(of: data, from: at, to: end)),
    data: data,
    at: end,
    step: add(left: step, right: 1),
    mode: mode,
  )
}

type Verdict =
  | Holds
  | Broken

function check(label: String, passed: Verdict): Int {
  if (passed == Holds) {
    return 0
  }
  io.print(message: "FAIL " + label)
  return 1
}

function checkHex(label: String, actual: Result<Bytes, CryptoError>, expected: String): Int {
  return match actual {
    Ok(value) => check(label: label, passed: crypto.encodeHex(of: value) == expected ? Holds : Broken),
    Err(error) => check(label: label + ": " + error.message, passed: Broken),
  }
}

function modeName(mode: Int): String {
  return match mode { 0 => "whole", 1 => "bytewise", _ => "uneven" }
}

let keys: List<NamedBytes> = [
  NamedBytes(name: "none", value: bytes.empty),
  NamedBytes(name: "short", value: bytes.fromUtf8(of: "key")),
  NamedBytes(name: "nul", value: bytes.u8List(of: [0, 1, 0])),
  NamedBytes(name: "block", value: doubled(of: bytes.fromUtf8(of: "k"), times: 6)),
  NamedBytes(name: "long", value: bytes.concat(
    left: doubled(of: bytes.fromUtf8(of: "k"), times: 6),
    right: bytes.fromUtf8(of: "k"),
  )),
  NamedBytes(name: "huge", value: pattern(count: 1024, multiplier: 13, offset: 5)),
]

function digestCase(message: NamedBytes, mode: Int): Result<Int, TestFailure> {
  let suffix = message.name + " " + modeName(mode: mode)
  let sha1 = checkHex(
    label: "sha1 " + suffix,
    actual: crypto.sha1Finish(hasher: feedSha1(hasher: crypto.sha1Start(), data: message.value, at: 0, step: 0, mode: mode)),
    expected: try oracle(name: "sha1." + message.name),
  )
  let sha256 = checkHex(
    label: "sha256 " + suffix,
    actual: crypto.sha256Finish(hasher: feedSha256(hasher: crypto.sha256Start(), data: message.value, at: 0, step: 0, mode: mode)),
    expected: try oracle(name: "sha256." + message.name),
  )
  return Ok(add(left: add(left: sha1, right: sha256), right: try hmacCases(keys: keys, message: message, mode: mode)))
}

function hmacCases(keys: List<NamedBytes>, message: NamedBytes, mode: Int): Result<Int, TestFailure> {
  return Ok(match keys {
    [] => 0,
    [key, ...rest] => add(
      left: checkHex(
        label: "hmac " + key.name + " " + message.name + " " + modeName(mode: mode),
        actual: crypto.hmacSha256Finish(mac: feedHmac(
          mac: crypto.hmacSha256Start(key: key.value),
          data: message.value,
          at: 0,
          step: 0,
          mode: mode,
        )),
        expected: try oracle(name: "hmac." + key.name + "." + message.name),
      ),
      right: try hmacCases(keys: rest, message: message, mode: mode),
    ),
  })
}

function digestMessages(messages: List<NamedBytes>): Result<Int, TestFailure> {
  return Ok(match messages {
    [] => 0,
    [message, ...rest] => {
      let whole = try digestCase(message: message, mode: 0)
      let uneven = try digestCase(message: message, mode: 2)
      let bytewise = if (bytes.length(of: message.value) <= 1000) {
        produce try digestCase(message: message, mode: 1)
      } else {
        produce 0
      }
      produce add(left: add(left: whole, right: uneven), right: add(left: bytewise, right: try digestMessages(messages: rest)))
    },
  })
}

function repeatSha256(hasher: =Sha256Hasher, chunk: Bytes, remaining: Int): =Sha256Hasher {
  if (remaining == 0) {
    return hasher
  }
  return repeatSha256(
    hasher: crypto.sha256Update(hasher: hasher, chunk: chunk),
    chunk: chunk,
    remaining: sub(left: remaining, right: 1),
  )
}

function repeatHmac(mac: =HmacSha256, chunk: Bytes, remaining: Int): =HmacSha256 {
  if (remaining == 0) {
    return mac
  }
  return repeatHmac(
    mac: crypto.hmacSha256Update(mac: mac, chunk: chunk),
    chunk: chunk,
    remaining: sub(left: remaining, right: 1),
  )
}

// 70 x 1 MiB: the stream exceeds the one-shot 64 MiB input bound.
function largeStreams(mebibyte: Bytes): Result<Int, TestFailure> {
  let sha = checkHex(
    label: "sha256 70 MiB stream",
    actual: crypto.sha256Finish(hasher: repeatSha256(hasher: crypto.sha256Start(), chunk: mebibyte, remaining: 70)),
    expected: try oracle(name: "sha256.70mib"),
  )
  let mac = checkHex(
    label: "hmac 70 MiB stream",
    actual: crypto.hmacSha256Finish(mac: repeatHmac(
      mac: crypto.hmacSha256Start(key: pattern(count: 1024, multiplier: 13, offset: 5)),
      chunk: mebibyte,
      remaining: 70,
    )),
    expected: try oracle(name: "hmac.70mib"),
  )
  return Ok(add(left: sha, right: mac))
}

type =SealFeed =
  | SealFed(sealer: =Aes256GcmSealer, ciphertext: Bytes)
  | SealBroken(error: CryptoError)

type =OpenFeed =
  | OpenFed(opener: =Aes256GcmOpener, plaintext: Bytes)
  | OpenBroken(error: CryptoError)

function feedSeal(sealer: =Aes256GcmSealer, data: Bytes, at: Int, step: Int, mode: Int, acc: Bytes): =SealFeed {
  let length = bytes.length(of: data)
  if (at >= length) {
    return SealFed(sealer: sealer, ciphertext: acc)
  }
  let end = chunkEnd(at: at, length: length, step: step, mode: mode)
  return match crypto.aes256GcmSealUpdate(sealer: sealer, chunk: bytes.slice(of: data, from: at, to: end)) {
    Aes256GcmSealedChunk(=next, ciphertext) => feedSeal(
      sealer: next,
      data: data,
      at: end,
      step: add(left: step, right: 1),
      mode: mode,
      acc: bytes.concat(left: acc, right: ciphertext),
    ),
    Aes256GcmSealFailed(error) => SealBroken(error: error),
  }
}

function feedOpen(opener: =Aes256GcmOpener, data: Bytes, at: Int, step: Int, mode: Int, acc: Bytes): =OpenFeed {
  let length = bytes.length(of: data)
  if (at >= length) {
    return OpenFed(opener: opener, plaintext: acc)
  }
  let end = chunkEnd(at: at, length: length, step: step, mode: mode)
  return match crypto.aes256GcmOpenUpdate(opener: opener, chunk: bytes.slice(of: data, from: at, to: end)) {
    Aes256GcmOpenedChunk(=next, plaintext) => feedOpen(
      opener: next,
      data: data,
      at: end,
      step: add(left: step, right: 1),
      mode: mode,
      acc: bytes.concat(left: acc, right: plaintext),
    ),
    Aes256GcmOpenFailed(error) => OpenBroken(error: error),
  }
}

type Sealing = Sealing(ciphertext: Bytes, tag: Bytes)

function streamSeal(key: Aes256GcmKey, nonce: GcmNonce, plaintext: Bytes, associatedData: Bytes, mode: Int): Result<Sealing, CryptoError> {
  return match crypto.aes256GcmSealStart(key: key, nonce: nonce, associatedData: associatedData) {
    Err(error) => Err(error),
    Ok(=sealer) => match feedSeal(sealer: sealer, data: plaintext, at: 0, step: 0, mode: mode, acc: bytes.empty) {
      SealBroken(error) => Err(error),
      SealFed(=done, ciphertext) => match crypto.aes256GcmSealFinish(sealer: done) {
        Err(error) => Err(error),
        Ok(tag) => Ok(Sealing(ciphertext: ciphertext, tag: tag)),
      },
    },
  }
}

function streamOpen(key: Aes256GcmKey, nonce: GcmNonce, ciphertext: Bytes, tag: Bytes, associatedData: Bytes, mode: Int): Result<Bytes, CryptoError> {
  return match crypto.aes256GcmOpenStart(key: key, nonce: nonce, associatedData: associatedData) {
    Err(error) => Err(error),
    Ok(=opener) => match feedOpen(opener: opener, data: ciphertext, at: 0, step: 0, mode: mode, acc: bytes.empty) {
      OpenBroken(error) => Err(error),
      OpenFed(=done, plaintext) => match crypto.aes256GcmOpenFinish(opener: done, tag: tag) {
        Err(error) => Err(error),
        Ok(final) => Ok(bytes.concat(left: plaintext, right: final)),
      },
    },
  }
}

// Large values are compared by SHA-256 so hex encoding stays small.
function fingerprint(of: Bytes): Result<String, TestFailure> {
  return Ok(match crypto.sha256Sync(of: of) {
    Ok(digest) => crypto.encodeHex(of: digest),
    Err(error) => try Err(TestFailure(message: "fingerprint: " + error.message)),
  })
}

function opens(label: String, result: Result<Bytes, CryptoError>, expected: Bytes): Result<Int, TestFailure> {
  return Ok(match result {
    Ok(value) => check(label: label, passed: (try fingerprint(of: value)) == (try fingerprint(of: expected)) ? Holds : Broken),
    Err(error) => check(label: label + ": " + error.message, passed: Broken),
  })
}

// Authentication failures must surface as the opener's CryptoError.
function rejects(label: String, result: Result<Bytes, CryptoError>): Int {
  return match result {
    Ok(_) => check(label: label + " accepted", passed: Broken),
    Err(error) => check(
      label: label + ": " + error.message,
      passed: string.contains(of: error.message, substring: "crypto.aes256GcmOpen") ? Holds : Broken,
    ),
  }
}

function flipFirst(of: Bytes): Bytes {
  let first = match bytes.readU8(of: of, at: 0) | Ok(value) => value | Err(_) => 0
  let flipped = match first % 2 | Ok(0) => add(left: first, right: 1) | _ => sub(left: first, right: 1)
  return bytes.concat(
    left: bytes.u8(of: flipped),
    right: bytes.slice(of: of, from: 1, to: bytes.length(of: of)),
  )
}

type GcmCase = GcmCase(name: String, plaintext: Bytes, associatedData: Bytes)

function gcmCase(key: Aes256GcmKey, nonce: GcmNonce, gcm: GcmCase, mode: Int): Result<Int, TestFailure> {
  let label = "gcm " + gcm.name + " " + modeName(mode: mode)
  return Ok(match streamSeal(key: key, nonce: nonce, plaintext: gcm.plaintext, associatedData: gcm.associatedData, mode: mode) {
    Err(error) => check(label: label + " seal: " + error.message, passed: Broken),
    Ok(sealing) => {
      let sealed = bytes.concat(left: sealing.ciphertext, right: sealing.tag)
      let tag = check(label: label + " node tag", passed: crypto.encodeHex(of: sealing.tag) == (try oracle(name: "gcm." + gcm.name + ".tag")) ? Holds : Broken)
      let node = checkHex(label: label + " node sealed", actual: crypto.sha256Sync(of: sealed), expected: try oracle(name: "gcm." + gcm.name + ".sealed256"))
      let oneShotSeal = check(label: label + " one-shot seal", passed: match crypto.aes256GcmSealSync(
        key: key, nonce: nonce, plaintext: gcm.plaintext, associatedData: gcm.associatedData,
      ) {
        Ok(value) => (try fingerprint(of: crypto.sealedBytes(sealed: value))) == (try fingerprint(of: sealed)) ? Holds : Broken,
        Err(_) => Broken,
      })
      let oneShotOpen = check(label: label + " one-shot open", passed: match crypto.aes256GcmSealed(value: sealed) {
        Err(_) => Broken,
        Ok(wire) => match crypto.aes256GcmOpenSync(key: key, nonce: nonce, sealed: wire, associatedData: gcm.associatedData) {
          Ok(value) => (try fingerprint(of: value)) == (try fingerprint(of: gcm.plaintext)) ? Holds : Broken,
          Err(_) => Broken,
        },
      })
      let opened = try opens(
        label: label + " stream open",
        result: streamOpen(key: key, nonce: nonce, ciphertext: sealing.ciphertext, tag: sealing.tag, associatedData: gcm.associatedData, mode: mode),
        expected: gcm.plaintext,
      )
      let negatives = if (mode == 2) {
        produce gcmNegatives(key: key, nonce: nonce, gcm: gcm, sealing: sealing, label: label)
      } else {
        produce 0
      }
      produce add(
        left: add(left: add(left: tag, right: node), right: add(left: oneShotSeal, right: oneShotOpen)),
        right: add(left: opened, right: negatives),
      )
    },
  })
}

function gcmNegatives(key: Aes256GcmKey, nonce: GcmNonce, gcm: GcmCase, sealing: Sealing, label: String): Int {
  let ciphertext = if (bytes.length(of: sealing.ciphertext) == 0) {
    produce 0
  } else {
    produce rejects(label: label + " tampered ciphertext", result: streamOpen(
      key: key, nonce: nonce, ciphertext: flipFirst(of: sealing.ciphertext), tag: sealing.tag,
      associatedData: gcm.associatedData, mode: 2,
    ))
  }
  let aad = rejects(label: label + " tampered aad", result: streamOpen(
    key: key, nonce: nonce, ciphertext: sealing.ciphertext, tag: sealing.tag,
    associatedData: bytes.concat(left: gcm.associatedData, right: bytes.fromUtf8(of: "x")), mode: 2,
  ))
  let tag = rejects(label: label + " tampered tag", result: streamOpen(
    key: key, nonce: nonce, ciphertext: sealing.ciphertext, tag: flipFirst(of: sealing.tag),
    associatedData: gcm.associatedData, mode: 2,
  ))
  let short = rejects(label: label + " 15-byte tag", result: streamOpen(
    key: key, nonce: nonce, ciphertext: sealing.ciphertext, tag: bytes.slice(of: sealing.tag, from: 0, to: 15),
    associatedData: gcm.associatedData, mode: 2,
  ))
  let long = rejects(label: label + " 17-byte tag", result: streamOpen(
    key: key, nonce: nonce, ciphertext: sealing.ciphertext, tag: bytes.concat(left: sealing.tag, right: bytes.u8(of: 0)),
    associatedData: gcm.associatedData, mode: 2,
  ))
  return add(left: add(left: ciphertext, right: aad), right: add(left: tag, right: add(left: short, right: long)))
}

function gcmCases(key: Aes256GcmKey, nonce: GcmNonce, cases: List<GcmCase>): Result<Int, TestFailure> {
  return Ok(match cases {
    [] => 0,
    [gcm, ...rest] => {
      let whole = try gcmCase(key: key, nonce: nonce, gcm: gcm, mode: 0)
      let uneven = try gcmCase(key: key, nonce: nonce, gcm: gcm, mode: 2)
      let bytewise = if (bytes.length(of: gcm.plaintext) <= 1000) {
        produce try gcmCase(key: key, nonce: nonce, gcm: gcm, mode: 1)
      } else {
        produce 0
      }
      produce add(left: add(left: whole, right: uneven), right: add(left: bytewise, right: try gcmCases(key: key, nonce: nonce, cases: rest)))
    },
  })
}

// Every abort releases its native context and library handle; LeakSanitizer
// runs of this program verify that.
function aborts(key: Aes256GcmKey, nonce: GcmNonce, oversized: Bytes): Int {
  crypto.sha256Abort(hasher: crypto.sha256Start())
  crypto.sha256Abort(hasher: crypto.sha256Update(hasher: crypto.sha256Start(), chunk: bytes.fromUtf8(of: "abc")))
  crypto.sha1Abort(hasher: crypto.sha1Update(hasher: crypto.sha1Start(), chunk: bytes.fromUtf8(of: "abc")))
  crypto.hmacSha256Abort(mac: crypto.hmacSha256Update(
    mac: crypto.hmacSha256Start(key: pattern(count: 100, multiplier: 3, offset: 0)),
    chunk: bytes.fromUtf8(of: "abc"),
  ))
  let sealAbort = match crypto.aes256GcmSealStart(key: key, nonce: nonce, associatedData: bytes.fromUtf8(of: "aad")) {
    Err(_) => 1,
    Ok(=sealer) => match crypto.aes256GcmSealUpdate(sealer: sealer, chunk: bytes.fromUtf8(of: "partial")) {
      Aes256GcmSealedChunk(=next, _) => {
        crypto.aes256GcmSealAbort(sealer: next)
        produce 0
      },
      Aes256GcmSealFailed(_) => 1,
    },
  }
  let openAbort = match crypto.aes256GcmOpenStart(key: key, nonce: nonce, associatedData: bytes.empty) {
    Err(_) => 1,
    Ok(=opener) => match crypto.aes256GcmOpenUpdate(opener: opener, chunk: bytes.fromUtf8(of: "partial")) {
      Aes256GcmOpenedChunk(=next, _) => {
        crypto.aes256GcmOpenAbort(opener: next)
        produce 0
      },
      Aes256GcmOpenFailed(_) => 1,
    },
  }
  let immediate = match crypto.aes256GcmOpenStart(key: key, nonce: nonce, associatedData: bytes.empty) {
    Err(_) => 1,
    Ok(=opener) => {
      crypto.aes256GcmOpenAbort(opener: opener)
      produce 0
    },
  }
  // A chunk over 64 MiB is rejected before any output allocation and the
  // failed step releases the sealer.
  let oversizedChunk = match crypto.aes256GcmSealStart(key: key, nonce: nonce, associatedData: bytes.empty) {
    Err(_) => 1,
    Ok(=sealer) => match crypto.aes256GcmSealUpdate(sealer: sealer, chunk: oversized) {
      Aes256GcmSealedChunk(=next, _) => {
        crypto.aes256GcmSealAbort(sealer: next)
        produce 1
      },
      Aes256GcmSealFailed(error) => if (string.contains(of: error.message, substring: "64 MiB")) { produce 0 } else { produce 1 },
    },
  }
  return add(
    left: add(left: check(label: "seal abort", passed: sealAbort == 0 ? Holds : Broken), right: check(label: "open abort", passed: openAbort == 0 ? Holds : Broken)),
    right: add(left: check(label: "immediate open abort", passed: immediate == 0 ? Holds : Broken), right: check(label: "oversized chunk", passed: oversizedChunk == 0 ? Holds : Broken)),
  )
}

function unwrapKey(result: Result<Aes256GcmKey, CryptoError>): Result<Aes256GcmKey, TestFailure> {
  return Ok(match result | Ok(value) => value | Err(_) => try Err(TestFailure(message: "test key")))
}

function unwrapNonce(result: Result<GcmNonce, CryptoError>): Result<GcmNonce, TestFailure> {
  return Ok(match result | Ok(value) => value | Err(_) => try Err(TestFailure(message: "test nonce")))
}

function checks(): Result<Int, TestFailure> {
  let small = pattern(count: 1000, multiplier: 7, offset: 3)
  let medium = pattern(count: 200003, multiplier: 7, offset: 3)
  let digests = try digestMessages(messages: [
    NamedBytes(name: "empty", value: bytes.empty),
    NamedBytes(name: "abc", value: bytes.fromUtf8(of: "abc")),
    NamedBytes(name: "nul", value: bytes.u8List(of: [0, 0, 255, 0])),
    NamedBytes(name: "block", value: pattern(count: 64, multiplier: 7, offset: 3)),
    NamedBytes(name: "small", value: small),
    NamedBytes(name: "medium", value: medium),
  ])
  let mebibyte = doubled(of: bytes.fromUtf8(of: "0123456789abcdef"), times: 16)
  let large = match env.get(name: "CRYPTO_STREAMING_SKIP_LARGE") {
    Ok(Some(_)) | Err(_) => 0,
    Ok(None) => try largeStreams(mebibyte: mebibyte),
  }
  let key = try unwrapKey(result: crypto.aes256GcmKey(value: pattern(count: 32, multiplier: 11, offset: 1)))
  let nonce = try unwrapNonce(result: crypto.gcmNonce(value: pattern(count: 12, multiplier: 5, offset: 9)))
  let gcm = match env.get(name: "CRYPTO_STREAMING_SKIP_GCM") {
    Ok(Some(_)) | Err(_) => 0,
    Ok(None) => add(
      left: try gcmCases(key: key, nonce: nonce, cases: [
        GcmCase(name: "empty", plaintext: bytes.empty, associatedData: bytes.empty),
        GcmCase(name: "aadOnly", plaintext: bytes.empty, associatedData: bytes.fromUtf8(of: "header")),
        GcmCase(name: "small", plaintext: small, associatedData: bytes.empty),
        GcmCase(name: "medium", plaintext: medium, associatedData: pattern(count: 77, multiplier: 3, offset: 1)),
      ]),
      right: aborts(
        key: key,
        nonce: nonce,
        oversized: bytes.concat(left: doubled(of: mebibyte, times: 6), right: bytes.fromUtf8(of: "!")),
      ),
    ),
  }
  let failures = add(left: add(left: digests, right: large), right: gcm)
  if (failures == 0) {
    io.print(message: "crypto streaming: all checks passed")
  }
  return Ok(failures)
}

export function main(): Int {
  return match checks() {
    Ok(code) => code,
    Err(failure) => {
      log.error(message: failure.message)
      produce 1
    },
  }
}
