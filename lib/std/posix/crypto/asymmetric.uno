// posix:crypto/asymmetric — public-key signatures, key agreement, HKDF, scrypt and
// RFC 8291 Web Push encryption over OpenSSL 3 libcrypto.
//
// libcrypto is resolved with dlopen/dlsym and described only by its public
// opaque struct tags and exact function-pointer ABIs: no OpenSSL header and no
// link-time dependency. The first operation loads it for the whole process.
//
// Every OpenSSL key and context is a linear value from the moment libcrypto
// returns it, so the checker rejects any path that does not free it exactly
// once. P-256 and RSA keys enter OpenSSL as DER assembled here from fixed
// prefixes, which needs no BIGNUM, OSSL_PARAM or EC_GROUP objects.
//
// Inputs are raw protocol bytes. A malformed length or key is an error; only a
// well-formed signature that does not match is `Ok(false)`.

import "uno:bigint" as bigint
import { type BigInt } from "uno:bigint"
import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import { Drop, Keep } from "uno:core"
import "uno:crypto" as crypto
import "uno:list" as list
import "uno:ffi/storage" as managedStorage
import {
  type =Reservation,
  type =Storage,
  NullStorage,
  PresentStorage,
} from "uno:ffi/storage"
import "posix:crypto/random" as random

extern "<stdint.h>" for posix {}

extern "<dlfcn.h>" for posix {
  type "int" as CInt(value: Int)
  type "unsigned long" as HostULong(value: Int)
  type "uint64_t" as HostU64(value: Int)
  type "size_t" as HostSize(value: Int)
  type "void *" as VoidPointer
  type "void *" as DynamicLibrary
  type "void *" as DynamicSymbol
  type "char *" as DynamicError
  type "char const *" as ConstText
  type "struct engine_st *" as EnginePointer
  type "struct evp_md_st const *" as DigestPointer
  type "struct evp_cipher_st const *" as CipherPointer
  type "struct bio_st *" as BioPointer
  type "struct bio_method_st const *" as BioMethodPointer
  type "struct evp_pkey_st **" as KeyOutputPointer
  type "struct evp_pkey_ctx_st **" as KeyContextOutputPointer

  type "struct evp_pkey_st *" as =Key {
    null as keyMissing(of: *Key): Bool
  }
  type "struct evp_md_ctx_st *" as =DigestContext {
    null as digestContextMissing(of: *DigestContext): Bool
  }
  type "struct evp_pkey_ctx_st *" as =KeyContext {
    null as keyContextMissing(of: *KeyContext): Bool
  }
  type "struct evp_cipher_ctx_st *" as =CipherContext {
    null as cipherContextMissing(of: *CipherContext): Bool
  }

  mutable view "void **" as SymbolTable {
    interpret as symbolTable(of: VoidPointer): SymbolTable
    get value as retainedLibrary(of: SymbolTable): DynamicLibrary
    set value as retainLibrary(of: SymbolTable, to: DynamicLibrary): void
    get index as cachedSymbol(of: SymbolTable, index: Int): DynamicSymbol
    set index as cacheSymbol(of: SymbolTable, index: Int, to: DynamicSymbol): void
  }

  storage "size_t" as =Length {
    zeroed as makeLength(): =Length
    get value as lengthValue(of: *Length): HostSize
    set value as setLength(of: *Length, to: HostSize): void
    end as endLength(of: =Length): void
  }

  storage "int" as =Written {
    zeroed as makeWritten(): =Written
    get value as writtenValue(of: *Written): CInt
    end as endWritten(of: =Written): void
  }

  constant "NULL" as nullVoid: VoidPointer
  constant "NULL" as nullLibrary: DynamicLibrary
  constant "NULL" as nullSymbol: DynamicSymbol
  constant "NULL" as nullDynamicError: DynamicError
  constant "NULL" as nullConstText: ConstText
  constant "NULL" as nullEngine: EnginePointer
  constant "NULL" as nullDigest: DigestPointer
  constant "NULL" as nullBio: BioPointer
  constant "NULL" as nullKeyOutput: KeyOutputPointer
  constant "NULL" as nullKeyContextOutput: KeyContextOutputPointer
  constant "RTLD_NOW" as loadNow: CInt
  constant "RTLD_LOCAL" as loadLocal: CInt

  function "dlopen" as openLibrary(path: *String, mode: CInt): DynamicLibrary
  function "dlsym" as loadSymbol(library: DynamicLibrary, name: *String): DynamicSymbol
  function "dlerror" as loaderError(): DynamicError
  function "dlclose" as closeLibrary(library: DynamicLibrary): CInt

  function type "unsigned long (*)(void)" as =UnsignedLongFunction {
    symbol as unsignedLongFunction(of: DynamicSymbol): =UnsignedLongFunction
    call as callUnsignedLong(fn: *=UnsignedLongFunction): HostULong
    end as endUnsignedLong(fn: =UnsignedLongFunction): void
  }
  function type "void (*)(void)" as =ClearErrorsFunction {
    symbol as clearErrorsFunction(of: DynamicSymbol): =ClearErrorsFunction
    call as callClearErrors(fn: *=ClearErrorsFunction): void
    end as endClearErrors(fn: =ClearErrorsFunction): void
  }
  function type "char const *(*)(unsigned long)" as =ReasonTextFunction {
    symbol as reasonTextFunction(of: DynamicSymbol): =ReasonTextFunction
    call as callReasonText(fn: *=ReasonTextFunction, code: HostULong): ConstText
    end as endReasonText(fn: =ReasonTextFunction): void
  }
  function type "void (*)(void *, size_t)" as =CleanseFunction {
    symbol as cleanseFunction(of: DynamicSymbol): =CleanseFunction
    call as callCleanse(fn: *=CleanseFunction, storage: *Storage, count: HostSize): void
    end as endCleanse(fn: =CleanseFunction): void
  }
  function type "struct bio_method_st const *(*)(void)" as =BioMethodFunction {
    symbol as bioMethodFunction(of: DynamicSymbol): =BioMethodFunction
    call as callBioMethod(fn: *=BioMethodFunction): BioMethodPointer
    end as endBioMethod(fn: =BioMethodFunction): void
  }
  function type "struct bio_st *(*)(struct bio_method_st const *)" as =BioNewFunction {
    symbol as bioNewFunction(of: DynamicSymbol): =BioNewFunction
    call as callBioNew(fn: *=BioNewFunction, method: BioMethodPointer): BioPointer
    end as endBioNew(fn: =BioNewFunction): void
  }
  function type "int (*)(struct bio_st *, void const *, int)" as =BioWriteFunction {
    symbol as bioWriteFunction(of: DynamicSymbol): =BioWriteFunction
    call as callBioWrite(fn: *=BioWriteFunction, bio: BioPointer, source: *Bytes, length: CInt): CInt
    end as endBioWrite(fn: =BioWriteFunction): void
  }
  function type "int (*)(struct bio_st *)" as =BioFreeFunction {
    symbol as bioFreeFunction(of: DynamicSymbol): =BioFreeFunction
    call as callBioFree(fn: *=BioFreeFunction, bio: BioPointer): CInt
    end as endBioFree(fn: =BioFreeFunction): void
  }
  function type "struct evp_pkey_st *(*)(struct bio_st *, struct evp_pkey_st **)" as =KeyDecodeFunction {
    symbol as keyDecodeFunction(of: DynamicSymbol): =KeyDecodeFunction
    call as callKeyDecode(fn: *=KeyDecodeFunction, bio: BioPointer, output: KeyOutputPointer): =Key
    end as endKeyDecode(fn: =KeyDecodeFunction): void
  }
  function type "struct evp_pkey_st *(*)(int, struct engine_st *, unsigned char const *, size_t)" as =RawKeyFunction {
    symbol as rawKeyFunction(of: DynamicSymbol): =RawKeyFunction
    call as callRawKey(fn: *=RawKeyFunction, kind: CInt, engine: EnginePointer, contents: *Bytes, length: HostSize): =Key
    end as endRawKey(fn: =RawKeyFunction): void
  }
  function type "void (*)(struct evp_pkey_st *)" as =KeyFreeFunction {
    symbol as keyFreeFunction(of: DynamicSymbol): =KeyFreeFunction
    call as callKeyFree(fn: *=KeyFreeFunction, key: =Key): void
    end as endKeyFree(fn: =KeyFreeFunction): void
  }
  function type "int (*)(struct evp_pkey_st const *, unsigned char *, size_t *)" as =RawPublicFunction {
    symbol as rawPublicFunction(of: DynamicSymbol): =RawPublicFunction
    call as callRawPublic(fn: *=RawPublicFunction, key: *Key, output: *Storage, length: *Length): CInt
    end as endRawPublic(fn: =RawPublicFunction): void
  }
  function type "int (*)(struct evp_pkey_st const *, char const *, unsigned char *, size_t, size_t *)" as =KeyOctetsFunction {
    symbol as keyOctetsFunction(of: DynamicSymbol): =KeyOctetsFunction
    call as callKeyOctets(fn: *=KeyOctetsFunction, key: *Key, name: *String, output: *Storage, capacity: HostSize, length: *Length): CInt
    end as endKeyOctets(fn: =KeyOctetsFunction): void
  }
  function type "struct evp_md_st const *(*)(void)" as =DigestFunction {
    symbol as digestFunction(of: DynamicSymbol): =DigestFunction
    call as callDigest(fn: *=DigestFunction): DigestPointer
    end as endDigest(fn: =DigestFunction): void
  }
  function type "struct evp_md_ctx_st *(*)(void)" as =DigestContextNewFunction {
    symbol as digestContextNewFunction(of: DynamicSymbol): =DigestContextNewFunction
    call as callDigestContextNew(fn: *=DigestContextNewFunction): =DigestContext
    end as endDigestContextNew(fn: =DigestContextNewFunction): void
  }
  function type "void (*)(struct evp_md_ctx_st *)" as =DigestContextFreeFunction {
    symbol as digestContextFreeFunction(of: DynamicSymbol): =DigestContextFreeFunction
    call as callDigestContextFree(fn: *=DigestContextFreeFunction, context: =DigestContext): void
    end as endDigestContextFree(fn: =DigestContextFreeFunction): void
  }
  // EVP_DigestSignInit and EVP_DigestVerifyInit share one ABI.
  function type "int (*)(struct evp_md_ctx_st *, struct evp_pkey_ctx_st **, struct evp_md_st const *, struct engine_st *, struct evp_pkey_st *)" as =SignatureInitFunction {
    symbol as signatureInitFunction(of: DynamicSymbol): =SignatureInitFunction
    call as callSignatureInit(fn: *=SignatureInitFunction, context: *DigestContext, output: KeyContextOutputPointer, digest: DigestPointer, engine: EnginePointer, key: *Key): CInt
    end as endSignatureInit(fn: =SignatureInitFunction): void
  }
  function type "int (*)(struct evp_md_ctx_st *, unsigned char *, size_t *, unsigned char const *, size_t)" as =SignFunction {
    symbol as signFunction(of: DynamicSymbol): =SignFunction
    call as callSign(fn: *=SignFunction, context: *DigestContext, output: *Storage, length: *Length, message: *Bytes, messageLength: HostSize): CInt
    end as endSign(fn: =SignFunction): void
  }
  function type "int (*)(struct evp_md_ctx_st *, unsigned char const *, size_t, unsigned char const *, size_t)" as =VerifyFunction {
    symbol as verifyFunction(of: DynamicSymbol): =VerifyFunction
    call as callVerify(fn: *=VerifyFunction, context: *DigestContext, signature: *Bytes, signatureLength: HostSize, message: *Bytes, messageLength: HostSize): CInt
    end as endVerify(fn: =VerifyFunction): void
  }
  function type "struct evp_pkey_ctx_st *(*)(struct evp_pkey_st *, struct engine_st *)" as =KeyContextNewFunction {
    symbol as keyContextNewFunction(of: DynamicSymbol): =KeyContextNewFunction
    call as callKeyContextNew(fn: *=KeyContextNewFunction, key: *Key, engine: EnginePointer): =KeyContext
    end as endKeyContextNew(fn: =KeyContextNewFunction): void
  }
  function type "void (*)(struct evp_pkey_ctx_st *)" as =KeyContextFreeFunction {
    symbol as keyContextFreeFunction(of: DynamicSymbol): =KeyContextFreeFunction
    call as callKeyContextFree(fn: *=KeyContextFreeFunction, context: =KeyContext): void
    end as endKeyContextFree(fn: =KeyContextFreeFunction): void
  }
  function type "int (*)(struct evp_pkey_ctx_st *)" as =DeriveInitFunction {
    symbol as deriveInitFunction(of: DynamicSymbol): =DeriveInitFunction
    call as callDeriveInit(fn: *=DeriveInitFunction, context: *KeyContext): CInt
    end as endDeriveInit(fn: =DeriveInitFunction): void
  }
  function type "int (*)(struct evp_pkey_ctx_st *, struct evp_pkey_st *)" as =DerivePeerFunction {
    symbol as derivePeerFunction(of: DynamicSymbol): =DerivePeerFunction
    call as callDerivePeer(fn: *=DerivePeerFunction, context: *KeyContext, peer: *Key): CInt
    end as endDerivePeer(fn: =DerivePeerFunction): void
  }
  function type "int (*)(struct evp_pkey_ctx_st *, unsigned char *, size_t *)" as =DeriveFunction {
    symbol as deriveFunction(of: DynamicSymbol): =DeriveFunction
    call as callDerive(fn: *=DeriveFunction, context: *KeyContext, output: *Storage, length: *Length): CInt
    end as endDerive(fn: =DeriveFunction): void
  }
  function type "struct evp_cipher_st const *(*)(void)" as =CipherFunction {
    symbol as cipherFunction(of: DynamicSymbol): =CipherFunction
    call as callCipher(fn: *=CipherFunction): CipherPointer
    end as endCipher(fn: =CipherFunction): void
  }
  function type "struct evp_cipher_ctx_st *(*)(void)" as =CipherContextNewFunction {
    symbol as cipherContextNewFunction(of: DynamicSymbol): =CipherContextNewFunction
    call as callCipherContextNew(fn: *=CipherContextNewFunction): =CipherContext
    end as endCipherContextNew(fn: =CipherContextNewFunction): void
  }
  function type "void (*)(struct evp_cipher_ctx_st *)" as =CipherContextFreeFunction {
    symbol as cipherContextFreeFunction(of: DynamicSymbol): =CipherContextFreeFunction
    call as callCipherContextFree(fn: *=CipherContextFreeFunction, context: =CipherContext): void
    end as endCipherContextFree(fn: =CipherContextFreeFunction): void
  }
  function type "int (*)(struct evp_cipher_ctx_st *, struct evp_cipher_st const *, struct engine_st *, unsigned char const *, unsigned char const *, int)" as =CipherInitFunction {
    symbol as cipherInitFunction(of: DynamicSymbol): =CipherInitFunction
    call as callCipherInit(fn: *=CipherInitFunction, context: *CipherContext, cipher: CipherPointer, engine: EnginePointer, key: *Bytes, nonce: *Bytes, encrypting: CInt): CInt
    end as endCipherInit(fn: =CipherInitFunction): void
  }
  function type "int (*)(struct evp_cipher_ctx_st *, unsigned char *, int *, unsigned char const *, int)" as =CipherUpdateFunction {
    symbol as cipherUpdateFunction(of: DynamicSymbol): =CipherUpdateFunction
    call as callCipherAad(fn: *=CipherUpdateFunction, context: *CipherContext, output: VoidPointer, written: *Written, input: *Bytes, length: CInt): CInt
    call as callCipherUpdate(fn: *=CipherUpdateFunction, context: *CipherContext, output: *Storage, written: *Written, input: *Bytes, length: CInt): CInt
    end as endCipherUpdate(fn: =CipherUpdateFunction): void
  }
  function type "int (*)(struct evp_cipher_ctx_st *, unsigned char *, int *)" as =CipherFinalFunction {
    symbol as cipherFinalFunction(of: DynamicSymbol): =CipherFinalFunction
    call as callCipherFinal(fn: *=CipherFinalFunction, context: *CipherContext, output: *Storage, written: *Written): CInt
    end as endCipherFinal(fn: =CipherFinalFunction): void
  }
  function type "int (*)(struct evp_cipher_ctx_st *, int, int, void *)" as =CipherControlFunction {
    symbol as cipherControlFunction(of: DynamicSymbol): =CipherControlFunction
    call as callCipherControl(fn: *=CipherControlFunction, context: *CipherContext, command: CInt, length: CInt, tag: *Storage): CInt
    end as endCipherControl(fn: =CipherControlFunction): void
  }
  function type "int (*)(char const *, size_t, unsigned char const *, size_t, uint64_t, uint64_t, uint64_t, uint64_t, unsigned char *, size_t)" as =ScryptFunction {
    symbol as scryptFunction(of: DynamicSymbol): =ScryptFunction
    call as callScrypt(fn: *=ScryptFunction, password: *Bytes, passwordLength: HostSize, salt: *Bytes, saltLength: HostSize, n: HostU64, r: HostU64, p: HostU64, maxMem: HostU64, output: *Storage, length: HostSize): CInt
    end as endScrypt(fn: =ScryptFunction): void
  }
}

extern "<stdlib.h>" for posix {
  function "calloc" as hostAllocateZeroed(count: HostSize, size: HostSize): VoidPointer
  function "malloc" as hostAllocate(capacity: HostSize): =Storage
  function "free" as hostRelease(storage: =Storage): void
}

extern "<pthread.h>" for posix {
  type "pthread_mutexattr_t const *" as MutexAttributes

  mutable view "pthread_mutex_t *" as Mutex {
    interpret as mutexAt(of: VoidPointer): Mutex
  }

  constant "sizeof(pthread_mutex_t)" as mutexBytes: HostSize
  constant "NULL" as defaultMutexAttributes: MutexAttributes

  function "pthread_mutex_init" as initializeMutex(mutex: Mutex, attributes: MutexAttributes): CInt
  function "pthread_mutex_lock" as lockMutex(mutex: Mutex): CInt
  function "pthread_mutex_unlock" as unlockMutex(mutex: Mutex): CInt
}

extern "<string.h>" for posix {
  function "memset" as hostFill(destination: *Storage, value: CInt, count: HostSize): void
  function "memcpy" as hostCopyText(destination: *Storage, source: ConstText, count: HostSize): void
  function "memcpy" as hostCopyBytes(destination: *Storage, source: *Bytes, count: HostSize): void
  function "strlen" as hostTextLength(text: ConstText): HostSize
}

export type CryptoAsymError =
  /// OpenSSL 3 libcrypto could not be loaded.
  | CryptoAsymUnavailable(message: String)
  /// A length, parameter or key that the algorithm does not admit.
  | CryptoAsymInvalidInput(message: String)
  /// AES-GCM rejected the tag: wrong key, nonce or associated data, or
  /// modified ciphertext. No plaintext is released.
  | CryptoAsymAuthenticationFailed
  /// Valid input that OpenSSL or the host could not process.
  | CryptoAsymOperationFailed(message: String)

type Symbols = Symbols(
  errorClear: DynamicSymbol,
  errorPeekLast: DynamicSymbol,
  errorReason: DynamicSymbol,
  cleanse: DynamicSymbol,
  bioMemory: DynamicSymbol,
  bioNew: DynamicSymbol,
  bioWrite: DynamicSymbol,
  bioFree: DynamicSymbol,
  decodePrivate: DynamicSymbol,
  decodePublic: DynamicSymbol,
  rawPrivate: DynamicSymbol,
  rawPublic: DynamicSymbol,
  getRawPublic: DynamicSymbol,
  getOctets: DynamicSymbol,
  keyFree: DynamicSymbol,
  sha256: DynamicSymbol,
  digestContextNew: DynamicSymbol,
  digestContextFree: DynamicSymbol,
  signInit: DynamicSymbol,
  sign: DynamicSymbol,
  verifyInit: DynamicSymbol,
  verify: DynamicSymbol,
  keyContextNew: DynamicSymbol,
  keyContextFree: DynamicSymbol,
  deriveInit: DynamicSymbol,
  derivePeer: DynamicSymbol,
  derive: DynamicSymbol,
  aes128Gcm: DynamicSymbol,
  cipherContextNew: DynamicSymbol,
  cipherContextFree: DynamicSymbol,
  cipherInit: DynamicSymbol,
  cipherUpdate: DynamicSymbol,
  cipherFinal: DynamicSymbol,
  cipherControl: DynamicSymbol,
  scrypt: DynamicSymbol,
)

type =Buffer = Buffer(storage: =Storage, reservation: =Reservation, capacity: Int)

type =BufferStep =
  | BufferReady(buffer: =Buffer)
  | BufferUnavailable

type SigningScheme = Ed25519Scheme | Sha256Scheme

type ScalarRange = ScalarInRange | ScalarOutOfRange

let cryptoCandidates: List<String> = [
  "libcrypto.so.3",
  "/opt/homebrew/opt/openssl@3/lib/libcrypto.3.dylib",
  "/opt/homebrew/lib/libcrypto.3.dylib",
  "/usr/local/opt/openssl@3/lib/libcrypto.3.dylib",
  "/usr/local/lib/libcrypto.3.dylib",
  "libcrypto.3.dylib",
]

// OPENSSL_VERSION_NUMBER for 3.0.0: 0x30000000.
let minimumOpenSslVersion: Int = 805306368
// EVP_PKEY_ED25519 (NID_ED25519).
let ed25519KeyType: Int = 1087
// EVP_CTRL_AEAD_GET_TAG and EVP_CTRL_AEAD_SET_TAG.
let controlGetTag: Int = 16
let controlSetTag: Int = 17
// The bound uno:crypto uses; it keeps every length within OpenSSL's `int`.
let maximumInputBytes: Int = 67108864
// RFC 8188 record size. One record holds the plaintext, its 0x02 delimiter and
// the tag, and RFC 8291 section 4 requires `rs` to exceed their sum.
let webPushRecordSize: Int = 4096
let webPushMaximumPlaintext: Int = 4078

// PKCS #8 PrivateKeyInfo of an RFC 5915 P-256 key up to its 32-byte secret;
// OpenSSL computes the omitted public key.
let p256PrivatePrefix: Bytes = bytes.fromIntList(of: [
  48, 65, 2, 1, 0, 48, 19, 6, 7, 42, 134, 72, 206, 61, 2, 1, 6, 8, 42, 134, 72,
  206, 61, 3, 1, 7, 4, 39, 48, 37, 2, 1, 1, 4, 32,
])
// SubjectPublicKeyInfo of a P-256 key up to its 65-byte SEC1 point.
let p256PublicPrefix: Bytes = bytes.fromIntList(of: [
  48, 89, 48, 19, 6, 7, 42, 134, 72, 206, 61, 2, 1, 6, 8, 42, 134, 72, 206, 61,
  3, 1, 7, 3, 66, 0,
])
// AlgorithmIdentifier { rsaEncryption, NULL }.
let rsaAlgorithm: Bytes = bytes.fromIntList(of: [
  48, 13, 6, 9, 42, 134, 72, 134, 247, 13, 1, 1, 1, 5, 0,
])
// The P-256 group order, big-endian.
let p256Order: Bytes = bytes.fromIntList(of: [
  255, 255, 255, 255, 0, 0, 0, 0, 255, 255, 255, 255, 255, 255, 255, 255, 188,
  230, 250, 173, 167, 23, 158, 132, 243, 185, 202, 194, 252, 99, 37, 81,
])
let zeros32: Bytes = bytes.fromIntList(of: [
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0,
])

function exactAdd(left: Int, right: Int): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => panic("crypto_asym addition overflow"),
  }
}

function exactSub(left: Int, right: Int): Int {
  return match left - right {
    Ok(value) => value,
    Err(_) => panic("crypto_asym subtraction overflow"),
  }
}

function quotient(value: Int, divisor: Int): Int {
  return match value / divisor {
    Ok(result) => result,
    Err(_) => panic("crypto_asym division invariant"),
  }
}

function modulo(value: Int, divisor: Int): Int {
  return match value % divisor {
    Ok(result) => result,
    Err(_) => panic("crypto_asym modulo invariant"),
  }
}

function byteAt(of: Bytes, at: Int): Int {
  return match bytes.readU8(of: of, at: at) {
    Ok(value) => value,
    Err(_) => panic("crypto_asym byte index invariant"),
  }
}

function invalid(operation: String, detail: String): CryptoAsymError {
  return CryptoAsymInvalidInput(message: "crypto_asym." + operation + ": " + detail)
}

function failed(operation: String, detail: String): CryptoAsymError {
  return CryptoAsymOperationFailed(message: "crypto_asym." + operation + ": " + detail)
}

function requireLength(
  operation: String,
  name: String,
  value: Bytes,
  length: Int,
): Result<void, CryptoAsymError> {
  let actual = bytes.length(of: value)
  if (actual != length) {
    return Err(invalid(
      operation: operation,
      detail: name + " must be exactly " + inspect(length) + " bytes, not " + inspect(actual),
    ))
  }
  return Ok(void)
}

function requireBounded(
  operation: String,
  name: String,
  value: Bytes,
): Result<void, CryptoAsymError> {
  if (bytes.length(of: value) > maximumInputBytes) {
    return Err(invalid(operation: operation, detail: name + " must fit within 64 MiB"))
  }
  return Ok(void)
}

function loaderMode(): CInt {
  return CInt(value: exactAdd(left: loadNow.value, right: loadLocal.value))
}

function freeBioOrPanic(symbols: Symbols, bio: BioPointer): void {
  let =fn = bioFreeFunction(of: symbols.bioFree)
  let freed = callBioFree(fn: *fn, bio: bio)
  endBioFree(fn: fn)
  if (freed.value != 1) {
    return panic("BIO_free refused a live OpenSSL memory BIO")
  }
  return void
}

function closeLibraryOrPanic(library: DynamicLibrary): void {
  if (closeLibrary(library: library).value != 0) {
    // dlclose failure leaves the library live; returning would abandon the
    // only authority able to release it.
    return panic("dlclose failed for a live OpenSSL libcrypto handle")
  }
  return void
}

/// `dlerror` forgets the failure it reports, so one read leaves only the next
/// loader call's own failure pending.
function clearLoaderError(): void {
  return match loaderError() == nullDynamicError {
    true => void,
    false => void,
  }
}

function openFirstLibrary(candidates: List<String>): Result<DynamicLibrary, CryptoAsymError> {
  return match candidates {
    [] => Err(CryptoAsymUnavailable(message: "OpenSSL 3 libcrypto is unavailable")),
    [candidate, ...rest] => {
      // dlerror state is thread-local; clear it so only this call is observed.
      clearLoaderError()
      let library = openLibrary(path: *candidate, mode: loaderMode())
      let failure = loaderError()
      if (library != nullLibrary && failure == nullDynamicError) {
        produce Ok(library)
      } else {
        if (library != nullLibrary) {
          closeLibraryOrPanic(library: library)
        }
        produce openFirstLibrary(candidates: rest)
      }
    },
  }
}

function symbol(library: DynamicLibrary, name: String): Result<DynamicSymbol, CryptoAsymError> {
  clearLoaderError()
  let found = loadSymbol(library: library, name: *name)
  let failure = loaderError()
  return if (found != nullSymbol && failure == nullDynamicError) {
    produce Ok(found)
  } else {
    produce Err(CryptoAsymUnavailable(
      message: "OpenSSL 3 libcrypto is missing required symbol " + name,
    ))
  }
}

/// Intentional process-lifetime table: slot 0 is the retained libcrypto handle
/// and slots 1..35 are the symbols resolved from it. The handle is written
/// last, so it is NULL until every other slot is valid, and a failed load is
/// retried by the next operation. Importing this module only allocates the
/// table. Only `openCrypto` may reach it, holding `cryptoMutex`.
let cryptoTable: SymbolTable = allocateSymbolTable(slots: 36)
let cryptoMutex: Mutex = createMutex(size: mutexBytes)

function createMutex(size: HostSize): Mutex {
  let storage = hostAllocateZeroed(count: HostSize(value: 1), size: size)
  if (storage == nullVoid) {
    return panic("cannot allocate the libcrypto mutex")
  }
  let mutex = mutexAt(of: storage)
  if (initializeMutex(mutex: mutex, attributes: defaultMutexAttributes).value != 0) {
    return panic("cannot initialize the libcrypto mutex")
  }
  return mutex
}

function allocateSymbolTable(slots: Int): SymbolTable {
  let table = hostAllocateZeroed(count: HostSize(value: slots), size: HostSize(value: 8))
  if (table == nullVoid) {
    return panic("cannot allocate the libcrypto symbol table")
  }
  return symbolTable(of: table)
}

function cached(
  library: DynamicLibrary,
  slot: Int,
  name: String,
): Result<DynamicSymbol, CryptoAsymError> {
  if (retainedLibrary(of: cryptoTable) == library) {
    return Ok(cachedSymbol(of: cryptoTable, index: slot))
  }
  let found = try symbol(library: library, name: name)
  cacheSymbol(of: cryptoTable, index: slot, to: found)
  return Ok(found)
}

function loadSymbols(library: DynamicLibrary): Result<Symbols, CryptoAsymError> {
  let errorClear = try cached(library: library, slot: 1, name: "ERR_clear_error")
  let errorPeekLast = try cached(library: library, slot: 2, name: "ERR_peek_last_error")
  let errorReason = try cached(library: library, slot: 3, name: "ERR_reason_error_string")
  let cleanse = try cached(library: library, slot: 4, name: "OPENSSL_cleanse")
  let bioMemory = try cached(library: library, slot: 5, name: "BIO_s_mem")
  let bioNew = try cached(library: library, slot: 6, name: "BIO_new")
  let bioWrite = try cached(library: library, slot: 7, name: "BIO_write")
  let bioFree = try cached(library: library, slot: 8, name: "BIO_free")
  let decodePrivate = try cached(library: library, slot: 9, name: "d2i_PrivateKey_bio")
  let decodePublic = try cached(library: library, slot: 10, name: "d2i_PUBKEY_bio")
  let rawPrivate = try cached(library: library, slot: 11, name: "EVP_PKEY_new_raw_private_key")
  let rawPublic = try cached(library: library, slot: 12, name: "EVP_PKEY_new_raw_public_key")
  let getRawPublic = try cached(library: library, slot: 13, name: "EVP_PKEY_get_raw_public_key")
  let getOctets = try cached(library: library, slot: 14, name: "EVP_PKEY_get_octet_string_param")
  let keyFree = try cached(library: library, slot: 15, name: "EVP_PKEY_free")
  let sha256 = try cached(library: library, slot: 16, name: "EVP_sha256")
  let digestContextNew = try cached(library: library, slot: 17, name: "EVP_MD_CTX_new")
  let digestContextFree = try cached(library: library, slot: 18, name: "EVP_MD_CTX_free")
  let signInit = try cached(library: library, slot: 19, name: "EVP_DigestSignInit")
  let sign = try cached(library: library, slot: 20, name: "EVP_DigestSign")
  let verifyInit = try cached(library: library, slot: 21, name: "EVP_DigestVerifyInit")
  let verify = try cached(library: library, slot: 22, name: "EVP_DigestVerify")
  let keyContextNew = try cached(library: library, slot: 23, name: "EVP_PKEY_CTX_new")
  let keyContextFree = try cached(library: library, slot: 24, name: "EVP_PKEY_CTX_free")
  let deriveInit = try cached(library: library, slot: 25, name: "EVP_PKEY_derive_init")
  let derivePeer = try cached(library: library, slot: 26, name: "EVP_PKEY_derive_set_peer")
  let derive = try cached(library: library, slot: 27, name: "EVP_PKEY_derive")
  let aes128Gcm = try cached(library: library, slot: 28, name: "EVP_aes_128_gcm")
  let cipherContextNew = try cached(library: library, slot: 29, name: "EVP_CIPHER_CTX_new")
  let cipherContextFree = try cached(library: library, slot: 30, name: "EVP_CIPHER_CTX_free")
  let cipherInit = try cached(library: library, slot: 31, name: "EVP_CipherInit_ex")
  let cipherUpdate = try cached(library: library, slot: 32, name: "EVP_CipherUpdate")
  let cipherFinal = try cached(library: library, slot: 33, name: "EVP_CipherFinal_ex")
  let cipherControl = try cached(library: library, slot: 34, name: "EVP_CIPHER_CTX_ctrl")
  let scrypt = try cached(library: library, slot: 35, name: "EVP_PBE_scrypt")
  return Ok(Symbols(
    errorClear: errorClear,
    errorPeekLast: errorPeekLast,
    errorReason: errorReason,
    cleanse: cleanse,
    bioMemory: bioMemory,
    bioNew: bioNew,
    bioWrite: bioWrite,
    bioFree: bioFree,
    decodePrivate: decodePrivate,
    decodePublic: decodePublic,
    rawPrivate: rawPrivate,
    rawPublic: rawPublic,
    getRawPublic: getRawPublic,
    getOctets: getOctets,
    keyFree: keyFree,
    sha256: sha256,
    digestContextNew: digestContextNew,
    digestContextFree: digestContextFree,
    signInit: signInit,
    sign: sign,
    verifyInit: verifyInit,
    verify: verify,
    keyContextNew: keyContextNew,
    keyContextFree: keyContextFree,
    deriveInit: deriveInit,
    derivePeer: derivePeer,
    derive: derive,
    aes128Gcm: aes128Gcm,
    cipherContextNew: cipherContextNew,
    cipherContextFree: cipherContextFree,
    cipherInit: cipherInit,
    cipherUpdate: cipherUpdate,
    cipherFinal: cipherFinal,
    cipherControl: cipherControl,
    scrypt: scrypt,
  ))
}

function initialize(library: DynamicLibrary): Result<Symbols, CryptoAsymError> {
  let versionSymbol = try symbol(library: library, name: "OpenSSL_version_num")
  let =versionFn = unsignedLongFunction(of: versionSymbol)
  let version = callUnsignedLong(fn: *versionFn)
  endUnsignedLong(fn: versionFn)
  if (version.value < minimumOpenSslVersion) {
    return Err(CryptoAsymUnavailable(
      message: "posix:crypto/asymmetric requires OpenSSL >= 3.0; the loaded libcrypto reports "
        + inspect(version.value),
    ))
  }
  return loadSymbols(library: library)
}

/// The process-wide libcrypto symbols, loading and retaining the library on
/// first use. Every outcome of `openCryptoLocked`, including its early returns,
/// unlocks here.
function openCrypto(): Result<Symbols, CryptoAsymError> {
  if (lockMutex(mutex: cryptoMutex).value != 0) {
    return panic("cannot lock the libcrypto mutex")
  }
  let symbols = openCryptoLocked()
  if (unlockMutex(mutex: cryptoMutex).value != 0) {
    return panic("cannot unlock the libcrypto mutex")
  }
  return symbols
}

function openCryptoLocked(): Result<Symbols, CryptoAsymError> {
  let retained = retainedLibrary(of: cryptoTable)
  if (retained != nullLibrary) {
    return loadSymbols(library: retained)
  }
  let library = try openFirstLibrary(candidates: cryptoCandidates)
  return match initialize(library: library) {
    Ok(symbols) => {
      retainLibrary(of: cryptoTable, to: library)
      produce Ok(symbols)
    },
    Err(error) => {
      closeLibraryOrPanic(library: library)
      produce Err(error)
    },
  }
}

function allocate(capacity: Int): =BufferStep {
  let allocated = exactAdd(left: capacity, right: 1)
  let =reservation = managedStorage.reserve(bytes: allocated)
  let =allocation = hostAllocate(capacity: HostSize(value: allocated))
  return match managedStorage.observe(storage: allocation) {
    NullStorage(=missing) => {
      hostRelease(storage: missing)
      managedStorage.release(reservation: reservation)
      produce BufferUnavailable
    },
    PresentStorage(=storage) => BufferReady(buffer: Buffer(
      storage: storage,
      reservation: reservation,
      capacity: capacity,
    )),
  }
}

/// Releases a buffer that may hold a partial secret or unauthenticated
/// plaintext. OPENSSL_cleanse, unlike memset, survives dead-store elimination.
function discard(symbols: Symbols, buffer: =Buffer): void {
  let Buffer(=storage, =reservation, capacity) = buffer
  let =fn = cleanseFunction(of: symbols.cleanse)
  callCleanse(fn: *fn, storage: *storage, count: HostSize(value: capacity))
  endCleanse(fn: fn)
  hostRelease(storage: storage)
  managedStorage.release(reservation: reservation)
  return void
}

function freeze(buffer: =Buffer, initialized: Int): Bytes {
  let Buffer(=storage, =reservation, capacity) = buffer
  if (initialized < 0 || initialized > capacity) {
    hostRelease(storage: storage)
    managedStorage.release(reservation: reservation)
    return panic("crypto_asym initialized bytes exceed the buffer capacity")
  }
  hostFill(
    destination: *storage atBytes initialized,
    value: CInt(value: 0),
    count: HostSize(value: 1),
  )
  return bytes.adoptStorage(
    storage: storage,
    initializedBytes: initialized,
    reservation: reservation,
  )
}

function clearErrors(symbols: Symbols): void {
  let =fn = clearErrorsFunction(of: symbols.errorClear)
  callClearErrors(fn: *fn)
  endClearErrors(fn: fn)
  return void
}

function copyText(text: ConstText): Option<String> {
  if (text == nullConstText) {
    return None
  }
  let length = hostTextLength(text: text).value
  return match allocate(capacity: length) {
    BufferUnavailable => None,
    BufferReady(=buffer) => {
      let Buffer(=storage, =reservation, capacity) = buffer
      hostCopyText(destination: *storage, source: text, count: HostSize(value: length))
      produce bytes.toUtf8(of: freeze(
        buffer: Buffer(storage: storage, reservation: reservation, capacity: capacity),
        initialized: length,
      ))
    },
  }
}

/// `detail` with the most recent OpenSSL error reason, then a clean queue.
function withLastError(symbols: Symbols, detail: String): String {
  let =peekFn = unsignedLongFunction(of: symbols.errorPeekLast)
  let code = callUnsignedLong(fn: *peekFn)
  endUnsignedLong(fn: peekFn)
  if (code.value == 0) {
    return detail
  }
  let =reasonFn = reasonTextFunction(of: symbols.errorReason)
  let reason = callReasonText(fn: *reasonFn, code: code)
  endReasonText(fn: reasonFn)
  let text = match copyText(text: reason) {
    Some(value) => detail + ": " + value,
    None => detail + ": OpenSSL error " + inspect(code.value),
  }
  clearErrors(symbols: symbols)
  return text
}

/// Whether OpenSSL reported that a call wrote its output.
type OutputCall =
  | OutputWritten
  | OutputFailed

/// The bytes one OpenSSL call wrote, or its erased buffer and an error.
/// `succeeded` and the reported length must both hold.
function finishOutput(
  symbols: Symbols,
  buffer: =Buffer,
  succeeded: OutputCall,
  written: Int,
  minimum: Int,
  operation: String,
  detail: String,
): Result<Bytes, CryptoAsymError> {
  let Buffer(=storage, =reservation, capacity) = buffer
  let =whole = Buffer(storage: storage, reservation: reservation, capacity: capacity)
  if (succeeded == OutputWritten && written >= minimum && written <= capacity) {
    return Ok(freeze(buffer: whole, initialized: written))
  }
  discard(symbols: symbols, buffer: whole)
  return Err(failed(
    operation: operation,
    detail: withLastError(symbols: symbols, detail: detail),
  ))
}

function freeKey(symbols: Symbols, key: =Key): void {
  let =fn = keyFreeFunction(of: symbols.keyFree)
  callKeyFree(fn: *fn, key: key)
  endKeyFree(fn: fn)
  return void
}

/// Rejects the NULL that every OpenSSL key constructor returns on failure.
function requireKey(
  symbols: Symbols,
  key: =Key,
  operation: String,
  name: String,
): Result<=Key, CryptoAsymError> {
  if (keyMissing(of: *key)) {
    freeKey(symbols: symbols, key: key)
    return Err(invalid(
      operation: operation,
      detail: withLastError(symbols: symbols, detail: "OpenSSL rejected the " + name),
    ))
  }
  return Ok(key)
}

/// Decodes the DER `prefix || contents`. Joining them inside the memory BIO
/// keeps a second copy of a secret out of Uno's heap; BIO_free erases its own.
function decodeKey(
  symbols: Symbols,
  decoder: DynamicSymbol,
  prefix: Bytes,
  contents: Bytes,
  operation: String,
  name: String,
): Result<=Key, CryptoAsymError> {
  let =methodFn = bioMethodFunction(of: symbols.bioMemory)
  let method = callBioMethod(fn: *methodFn)
  endBioMethod(fn: methodFn)
  let =newFn = bioNewFunction(of: symbols.bioNew)
  let bio = callBioNew(fn: *newFn, method: method)
  endBioNew(fn: newFn)
  if (bio == nullBio) {
    return Err(failed(
      operation: operation,
      detail: withLastError(symbols: symbols, detail: "BIO_new failed"),
    ))
  }
  let prefixLength = bytes.length(of: prefix)
  let contentsLength = bytes.length(of: contents)
  let =writeFn = bioWriteFunction(of: symbols.bioWrite)
  let joined = callBioWrite(
    fn: *writeFn,
    bio: bio,
    source: *prefix,
    length: CInt(value: prefixLength),
  ).value == prefixLength
    && callBioWrite(
      fn: *writeFn,
      bio: bio,
      source: *contents,
      length: CInt(value: contentsLength),
    ).value == contentsLength
  endBioWrite(fn: writeFn)
  if (!joined) {
    freeBioOrPanic(symbols: symbols, bio: bio)
    return Err(failed(
      operation: operation,
      detail: withLastError(symbols: symbols, detail: "BIO_write failed"),
    ))
  }
  let =decodeFn = keyDecodeFunction(of: decoder)
  let =key = callKeyDecode(fn: *decodeFn, bio: bio, output: nullKeyOutput)
  endKeyDecode(fn: decodeFn)
  freeBioOrPanic(symbols: symbols, bio: bio)
  return requireKey(symbols: symbols, key: key, operation: operation, name: name)
}

function ed25519Key(
  symbols: Symbols,
  constructor: DynamicSymbol,
  raw: Bytes,
  operation: String,
  name: String,
): Result<=Key, CryptoAsymError> {
  let =fn = rawKeyFunction(of: constructor)
  let =key = callRawKey(
    fn: *fn,
    kind: CInt(value: ed25519KeyType),
    engine: nullEngine,
    contents: *raw,
    length: HostSize(value: bytes.length(of: raw)),
  )
  endRawKey(fn: fn)
  return requireKey(symbols: symbols, key: key, operation: operation, name: name)
}

function p256ScalarRange(secret32: Bytes): ScalarRange {
  return scalarRangeFrom(secret32: secret32, at: 31, borrow: 0, total: 0)
}

/// Whether 32 big-endian bytes are a scalar in [1, n - 1]. Every byte is
/// visited and combined without branching on its value.
function scalarRangeFrom(secret32: Bytes, at: Int, borrow: Int, total: Int): ScalarRange {
  if (at < 0) {
    return if (borrow == 1 && total != 0) {
      produce ScalarInRange
    } else {
      produce ScalarOutOfRange
    }
  }
  let byte = byteAt(of: secret32, at: at)
  let difference = exactSub(
    left: exactSub(left: exactAdd(left: 256, right: byte), right: byteAt(of: p256Order, at: at)),
    right: borrow,
  )
  return scalarRangeFrom(
    secret32: secret32,
    at: exactSub(left: at, right: 1),
    borrow: exactSub(left: 1, right: quotient(value: difference, divisor: 256)),
    total: exactAdd(left: total, right: byte),
  )
}

function p256PrivateKey(
  symbols: Symbols,
  secret32: Bytes,
  operation: String,
): Result<=Key, CryptoAsymError> {
  try requireLength(operation: operation, name: "secret32", value: secret32, length: 32)
  return match p256ScalarRange(secret32: secret32) {
    ScalarOutOfRange => Err(invalid(
      operation: operation,
      detail: "secret32 is zero or not below the P-256 group order",
    )),
    ScalarInRange => decodeKey(
      symbols: symbols,
      decoder: symbols.decodePrivate,
      prefix: p256PrivatePrefix,
      contents: secret32,
      operation: operation,
      name: "P-256 secret",
    ),
  }
}

/// Decoding rejects a point that is not on the curve; an uncompressed encoding
/// cannot express the point at infinity.
function p256PublicKeyFrom(
  symbols: Symbols,
  point65: Bytes,
  operation: String,
  name: String,
): Result<=Key, CryptoAsymError> {
  try requireLength(operation: operation, name: name, value: point65, length: 65)
  if (byteAt(of: point65, at: 0) != 4) {
    return Err(invalid(operation: operation, detail: name + " must be an uncompressed SEC1 point"))
  }
  return decodeKey(
    symbols: symbols,
    decoder: symbols.decodePublic,
    prefix: p256PublicPrefix,
    contents: point65,
    operation: operation,
    name: name,
  )
}

function freeDigestContext(symbols: Symbols, context: =DigestContext): void {
  let =fn = digestContextFreeFunction(of: symbols.digestContextFree)
  callDigestContextFree(fn: *fn, context: context)
  endDigestContextFree(fn: fn)
  return void
}

function newDigestContext(symbols: Symbols): =DigestContext {
  let =fn = digestContextNewFunction(of: symbols.digestContextNew)
  let =context = callDigestContextNew(fn: *fn)
  endDigestContextNew(fn: fn)
  return context
}

/// Ed25519 hashes internally and requires a NULL digest. An `rsaEncryption`
/// key with SHA-256 uses PKCS #1 v1.5, EVP_PKEY_RSA's documented default.
function schemeDigest(symbols: Symbols, scheme: SigningScheme): DigestPointer {
  return match scheme {
    Ed25519Scheme => nullDigest,
    Sha256Scheme => {
      let =fn = digestFunction(of: symbols.sha256)
      let digest = callDigest(fn: *fn)
      endDigest(fn: fn)
      produce digest
    },
  }
}

function signAndFree(
  symbols: Symbols,
  key: =Key,
  scheme: SigningScheme,
  message: Bytes,
  minimum: Int,
  capacity: Int,
  operation: String,
): Result<Bytes, CryptoAsymError> {
  return match allocate(capacity: capacity) {
    BufferUnavailable => {
      freeKey(symbols: symbols, key: key)
      produce Err(failed(operation: operation, detail: "out of memory"))
    },
    BufferReady(=buffer) => {
      let Buffer(=storage, =reservation, allocated) = buffer
      let digest = schemeDigest(symbols: symbols, scheme: scheme)
      let =context = newDigestContext(symbols: symbols)
      let =initFn = signatureInitFunction(of: symbols.signInit)
      let =signFn = signFunction(of: symbols.sign)
      let =length = makeLength()
      setLength(of: *length, to: HostSize(value: allocated))
      let succeeded = !digestContextMissing(of: *context)
        && callSignatureInit(
          fn: *initFn,
          context: *context,
          output: nullKeyContextOutput,
          digest: digest,
          engine: nullEngine,
          key: *key,
        ).value == 1
        && callSign(
          fn: *signFn,
          context: *context,
          output: *storage,
          length: *length,
          message: *message,
          messageLength: HostSize(value: bytes.length(of: message)),
        ).value == 1
      let written = lengthValue(of: *length).value
      endLength(of: length)
      endSignatureInit(fn: initFn)
      endSign(fn: signFn)
      freeDigestContext(symbols: symbols, context: context)
      freeKey(symbols: symbols, key: key)
      produce finishOutput(
        symbols: symbols,
        buffer: Buffer(storage: storage, reservation: reservation, capacity: allocated),
        succeeded: succeeded ? OutputWritten : OutputFailed,
        written: written,
        minimum: minimum,
        operation: operation,
        detail: "signing failed",
      )
    },
  }
}

function verifyAndFree(
  symbols: Symbols,
  key: =Key,
  scheme: SigningScheme,
  message: Bytes,
  signature: Bytes,
  operation: String,
): Result<Bool, CryptoAsymError> {
  let digest = schemeDigest(symbols: symbols, scheme: scheme)
  let =context = newDigestContext(symbols: symbols)
  let =initFn = signatureInitFunction(of: symbols.verifyInit)
  let initialized = !digestContextMissing(of: *context)
    && callSignatureInit(
      fn: *initFn,
      context: *context,
      output: nullKeyContextOutput,
      digest: digest,
      engine: nullEngine,
      key: *key,
    ).value == 1
  endSignatureInit(fn: initFn)
  let =verifyFn = verifyFunction(of: symbols.verify)
  let status = if (initialized) {
    produce callVerify(
      fn: *verifyFn,
      context: *context,
      signature: *signature,
      signatureLength: HostSize(value: bytes.length(of: signature)),
      message: *message,
      messageLength: HostSize(value: bytes.length(of: message)),
    ).value
  } else {
    produce -1
  }
  endVerify(fn: verifyFn)
  freeDigestContext(symbols: symbols, context: context)
  freeKey(symbols: symbols, key: key)
  // EVP_DigestVerify: 1 is a match, 0 a mismatch, anything else a failure.
  if (status == 1) {
    return Ok(true)
  }
  if (status == 0) {
    // A mismatch can still queue errors on this thread.
    clearErrors(symbols: symbols)
    return Ok(false)
  }
  return Err(failed(
    operation: operation,
    detail: withLastError(symbols: symbols, detail: "verification could not run"),
  ))
}

function derElement(tag: Int, content: Bytes): Bytes {
  let length = bytes.length(of: content)
  let header = if (length < 128) {
    produce [tag, length]
  } else if (length < 256) {
    produce [tag, 129, length]
  } else {
    produce [
      tag,
      130,
      quotient(value: length, divisor: 256),
      modulo(value: length, divisor: 256),
    ]
  }
  return bytes.concat(left: bytes.fromIntList(of: header), right: content)
}

function withoutLeadingZeros(of: Bytes, at: Int): Bytes {
  let length = bytes.length(of: of)
  if (at < length && byteAt(of: of, at: at) == 0) {
    return withoutLeadingZeros(of: of, at: exactAdd(left: at, right: 1))
  }
  return bytes.slice(of: of, from: at, to: length)
}

/// A DER INTEGER from an unsigned big-endian magnitude.
function derUnsigned(magnitude: Bytes): Bytes {
  let minimal = withoutLeadingZeros(of: magnitude, at: 0)
  let signBitClear = bytes.length(of: minimal) > 0 && byteAt(of: minimal, at: 0) < 128
  return derElement(
    tag: 2,
    content: if (signBitClear) {
      produce minimal
    } else {
      produce bytes.concat(left: bytes.u8(of: 0), right: minimal)
    },
  )
}

type DerInteger = DerInteger(value32: Bytes, end: Int)

/// The DER INTEGER at `at` as 32 big-endian bytes, when well formed.
function fixedInteger(der: Bytes, at: Int): Option<DerInteger> {
  let start = exactAdd(left: at, right: 2)
  if (start > bytes.length(of: der) || byteAt(of: der, at: at) != 2) {
    return None
  }
  let length = byteAt(of: der, at: exactAdd(left: at, right: 1))
  let end = exactAdd(left: start, right: length)
  if (length == 0 || end > bytes.length(of: der)) {
    return None
  }
  let magnitude = withoutLeadingZeros(of: bytes.slice(of: der, from: start, to: end), at: 0)
  let padding = exactSub(left: 32, right: bytes.length(of: magnitude))
  if (padding < 0) {
    return None
  }
  return Some(DerInteger(
    value32: bytes.concat(
      left: bytes.slice(of: zeros32, from: 0, to: padding),
      right: magnitude,
    ),
    end: end,
  ))
}

/// OpenSSL's DER `SEQUENCE { r, s }` as fixed-width `r || s`. Both integers are
/// at most 33 bytes, so every length is a single octet.
function rawEcdsaSignature(der: Bytes): Option<Bytes> {
  let length = bytes.length(of: der)
  if (
    length < 2
    || byteAt(of: der, at: 0) != 48
    || byteAt(of: der, at: 1) != exactSub(left: length, right: 2)
  ) {
    return None
  }
  return match fixedInteger(der: der, at: 2) {
    None => None,
    Some(r) => match fixedInteger(der: der, at: r.end) {
      None => None,
      Some(s) => if (s.end == length) {
        produce Some(bytes.concat(left: r.value32, right: s.value32))
      } else {
        produce None
      },
    },
  }
}

/// RFC 5869 HKDF-SHA256 (extract, then expand). `length` is 1 through 8160.
export function hkdfSha256(
  ikm: Bytes,
  salt: Bytes,
  info: Bytes,
  length: Int,
): Result<Bytes, CryptoAsymError> {
  if (length < 1 || length > 8160) {
    return Err(invalid(operation: "hkdfSha256", detail: "length must be between 1 and 8160"))
  }
  let pseudorandomKey = try hkdfHmac(key: salt, data: ikm)
  let blocks = try hkdfExpand(
    pseudorandomKey: pseudorandomKey,
    info: info,
    remaining: length,
    counter: 1,
    previous: bytes.empty,
    reversed: [],
  )
  return Ok(bytes.slice(
    of: bytes.concatAll(chunks: list.reverse(of: blocks)),
    from: 0,
    to: length,
  ))
}

function hkdfHmac(key: Bytes, data: Bytes): Result<Bytes, CryptoAsymError> {
  return match crypto.hmacSha256Sync(key: key, data: data) {
    Ok(digest) => Ok(digest),
    Err(error) => Err(invalid(operation: "hkdfSha256", detail: error.message)),
  }
}

function hkdfExpand(
  pseudorandomKey: Bytes,
  info: Bytes,
  remaining: Int,
  counter: Int,
  previous: Bytes,
  reversed: List<Bytes>,
): Result<List<Bytes>, CryptoAsymError> {
  if (remaining <= 0) {
    return Ok(reversed)
  }
  let block = try hkdfHmac(
    key: pseudorandomKey,
    data: bytes.concatAll(chunks: [previous, info, bytes.u8(of: counter)]),
  )
  return hkdfExpand(
    pseudorandomKey: pseudorandomKey,
    info: info,
    remaining: exactSub(left: remaining, right: 32),
    counter: exactAdd(left: counter, right: 1),
    previous: block,
    reversed: list.prepend(item: block, onto: reversed),
  )
}

let ed25519Prime: BigInt = hexInteger(
  of: "7fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffed",
)
// The Edwards25519 constant d = -121665 / 121666.
let ed25519D: BigInt = hexInteger(
  of: "52036cee2b6ffe738cc740797779e89800700a4d4141d8ab75eb4dca135978a3",
)
// The y coordinates of the eight points whose order divides 8. Both signs of x
// share a y: 1 (order 1), p - 1 (order 2), 0 (order 4) and two of order 8.
let ed25519SmallOrderY: List<BigInt> = [
  bigint.one,
  bigint.sub(left: ed25519Prime, right: bigint.one),
  bigint.zero,
  hexInteger(of: "7a03ac9277fdc74ec6cc392cfa53202a0f67100d760b3cba4fd84d3d706a17c7"),
  hexInteger(of: "05fc536d880238b13933c6d305acdfd5f098eff289f4c345b027b2c28f95e826"),
]

function hexInteger(of: String): BigInt {
  return match bigint.fromHex(of: of) {
    Ok(value) => value,
    Err(_) => panic("crypto_asym hexadecimal constant invariant"),
  }
}

/// The y coordinate of an RFC 8032 encoding: little-endian, without the sign of
/// x in the top bit.
function ed25519Y(encoded: Bytes, at: Int, sum: BigInt): BigInt {
  if (at < 0) {
    return sum
  }
  let byte = byteAt(of: encoded, at: at)
  let digit = if (at == 31) {
    produce modulo(value: byte, divisor: 128)
  } else {
    produce byte
  }
  return ed25519Y(
    encoded: encoded,
    at: exactSub(left: at, right: 1),
    sum: bigint.add(
      left: bigint.mul(left: sum, right: bigint.fromInt(of: 256)),
      right: bigint.fromInt(of: digit),
    ),
  )
}

function fieldMultiply(left: BigInt, right: BigInt): BigInt {
  return match bigint.rem(left: bigint.mul(left: left, right: right), right: ed25519Prime) {
    Ok(value) => value,
    Err(_) => panic("crypto_asym field modulus invariant"),
  }
}

function fieldSquare(of: BigInt, times: Int): BigInt {
  if (times == 0) {
    return of
  }
  return fieldSquare(
    of: fieldMultiply(left: of, right: of),
    times: exactSub(left: times, right: 1),
  )
}

/// `of` to the power 2^bits - 1, whose binary form is `bits` ones.
function fieldPowerOfOnes(of: BigInt, bits: Int): BigInt {
  if (bits == 1) {
    return of
  }
  let half = quotient(value: bits, divisor: 2)
  let power = fieldPowerOfOnes(of: of, bits: half)
  let doubled = fieldMultiply(left: fieldSquare(of: power, times: half), right: power)
  return if (modulo(value: bits, divisor: 2) == 0) {
    produce doubled
  } else {
    produce fieldMultiply(left: fieldSquare(of: doubled, times: 1), right: of)
  }
}

/// Euler's criterion: 1 exactly when `of` is a nonzero square modulo p. The
/// exponent (p - 1) / 2 is (2^250 - 1) * 2^4 + 6.
function fieldEuler(of: BigInt): BigInt {
  let square = fieldSquare(of: of, times: 1)
  return fieldMultiply(
    left: fieldSquare(of: fieldPowerOfOnes(of: of, bits: 250), times: 4),
    right: fieldMultiply(left: fieldSquare(of: square, times: 1), right: square),
  )
}

/// OpenSSL verifies under any 32 bytes. A key of small order accepts signatures
/// that anyone can forge, so only a canonical encoding of a curve point outside
/// the small subgroup may reach it.
function requireEd25519PublicKey(
  operation: String,
  publicKey32: Bytes,
): Result<void, CryptoAsymError> {
  try requireLength(
    operation: operation,
    name: "publicKey32",
    value: publicKey32,
    length: 32,
  )
  let y = ed25519Y(encoded: publicKey32, at: 31, sum: bigint.zero)
  if (!bigint.lt(left: y, right: ed25519Prime)) {
    return Err(invalid(operation: operation, detail: "publicKey32 is not a canonical encoding"))
  }
  // This also rejects x = 0 with its sign bit set, which needs y = 1 or p - 1.
  let smallOrder = list.filter(
    over: ed25519SmallOrderY,
    where: (item) => bigint.eq(left: item, right: y) ? Keep : Drop,
  )
  if (smallOrder != []) {
    return Err(invalid(operation: operation, detail: "publicKey32 is a point of small order"))
  }
  // x^2 = (y^2 - 1) / (d * y^2 + 1). The denominator is never zero, and a
  // quotient is a square exactly when the product is; here neither is zero.
  let ySquared = fieldMultiply(left: y, right: y)
  let product = fieldMultiply(
    left: bigint.sub(left: ySquared, right: bigint.one),
    right: bigint.add(
      left: fieldMultiply(left: ed25519D, right: ySquared),
      right: bigint.one,
    ),
  )
  if (!bigint.eq(left: fieldEuler(of: product), right: bigint.one)) {
    return Err(invalid(operation: operation, detail: "publicKey32 is not a point on the curve"))
  }
  return Ok(void)
}

/// The 32-byte RFC 8032 public key of a 32-byte seed.
export function ed25519PublicKey(seed32: Bytes): Result<Bytes, CryptoAsymError> {
  let operation = "ed25519PublicKey"
  try requireLength(operation: operation, name: "seed32", value: seed32, length: 32)
  let symbols = try openCrypto()
  let =key = try ed25519Key(
    symbols: symbols,
    constructor: symbols.rawPrivate,
    raw: seed32,
    operation: operation,
    name: "Ed25519 seed",
  )
  return match allocate(capacity: 32) {
    BufferUnavailable => {
      freeKey(symbols: symbols, key: key)
      produce Err(failed(operation: operation, detail: "out of memory"))
    },
    BufferReady(=buffer) => {
      let Buffer(=storage, =reservation, capacity) = buffer
      let =length = makeLength()
      setLength(of: *length, to: HostSize(value: capacity))
      let =fn = rawPublicFunction(of: symbols.getRawPublic)
      let status = callRawPublic(fn: *fn, key: *key, output: *storage, length: *length)
      endRawPublic(fn: fn)
      let written = lengthValue(of: *length).value
      endLength(of: length)
      freeKey(symbols: symbols, key: key)
      produce finishOutput(
        symbols: symbols,
        buffer: Buffer(storage: storage, reservation: reservation, capacity: capacity),
        succeeded: status.value == 1 ? OutputWritten : OutputFailed,
        written: written,
        minimum: capacity,
        operation: operation,
        detail: "EVP_PKEY_get_raw_public_key failed",
      )
    },
  }
}

/// The 64-byte RFC 8032 signature of `message` under a 32-byte seed.
export function ed25519Sign(seed32: Bytes, message: Bytes): Result<Bytes, CryptoAsymError> {
  let operation = "ed25519Sign"
  try requireLength(operation: operation, name: "seed32", value: seed32, length: 32)
  try requireBounded(operation: operation, name: "message", value: message)
  let symbols = try openCrypto()
  let =key = try ed25519Key(
    symbols: symbols,
    constructor: symbols.rawPrivate,
    raw: seed32,
    operation: operation,
    name: "Ed25519 seed",
  )
  return signAndFree(
    symbols: symbols,
    key: key,
    scheme: Ed25519Scheme,
    message: message,
    minimum: 64,
    capacity: 64,
    operation: operation,
  )
}

/// RFC 8032 verification. A public key that is not canonical, not on the curve
/// or of small order is an error, never `Ok(false)`.
export function ed25519Verify(
  publicKey32: Bytes,
  message: Bytes,
  signature64: Bytes,
): Result<Bool, CryptoAsymError> {
  let operation = "ed25519Verify"
  try requireLength(operation: operation, name: "signature64", value: signature64, length: 64)
  try requireBounded(operation: operation, name: "message", value: message)
  try requireEd25519PublicKey(operation: operation, publicKey32: publicKey32)
  let symbols = try openCrypto()
  let =key = try ed25519Key(
    symbols: symbols,
    constructor: symbols.rawPublic,
    raw: publicKey32,
    operation: operation,
    name: "Ed25519 public key",
  )
  return verifyAndFree(
    symbols: symbols,
    key: key,
    scheme: Ed25519Scheme,
    message: message,
    signature: signature64,
    operation: operation,
  )
}

/// The uncompressed SEC1 point `0x04 || x || y` of a P-256 secret scalar.
export function p256PublicKey(secret32: Bytes): Result<Bytes, CryptoAsymError> {
  let operation = "p256PublicKey"
  let symbols = try openCrypto()
  let =key = try p256PrivateKey(symbols: symbols, secret32: secret32, operation: operation)
  return match allocate(capacity: 65) {
    BufferUnavailable => {
      freeKey(symbols: symbols, key: key)
      produce Err(failed(operation: operation, detail: "out of memory"))
    },
    BufferReady(=buffer) => {
      let Buffer(=storage, =reservation, capacity) = buffer
      let =length = makeLength()
      let =fn = keyOctetsFunction(of: symbols.getOctets)
      // OSSL_PKEY_PARAM_PUB_KEY, uncompressed unless the key says otherwise.
      let name = "pub"
      let status = callKeyOctets(
        fn: *fn,
        key: *key,
        name: *name,
        output: *storage,
        capacity: HostSize(value: capacity),
        length: *length,
      )
      endKeyOctets(fn: fn)
      let written = lengthValue(of: *length).value
      endLength(of: length)
      freeKey(symbols: symbols, key: key)
      produce finishOutput(
        symbols: symbols,
        buffer: Buffer(storage: storage, reservation: reservation, capacity: capacity),
        succeeded: status.value == 1 ? OutputWritten : OutputFailed,
        written: written,
        minimum: capacity,
        operation: operation,
        detail: "EVP_PKEY_get_octet_string_param failed",
      )
    },
  }
}

/// ECDSA over SHA-256 as the fixed-width `r || s` of JWS ES256 and VAPID.
export function p256EcdsaSignRaw(
  secret32: Bytes,
  message: Bytes,
): Result<Bytes, CryptoAsymError> {
  let operation = "p256EcdsaSignRaw"
  try requireBounded(operation: operation, name: "message", value: message)
  let symbols = try openCrypto()
  let =key = try p256PrivateKey(symbols: symbols, secret32: secret32, operation: operation)
  let der = try signAndFree(
    symbols: symbols,
    key: key,
    scheme: Sha256Scheme,
    message: message,
    minimum: 8,
    capacity: 72,
    operation: operation,
  )
  return match rawEcdsaSignature(der: der) {
    Some(raw) => Ok(raw),
    None => Err(failed(operation: operation, detail: "OpenSSL returned a malformed signature")),
  }
}

export function p256EcdsaVerifyRaw(
  publicKey65: Bytes,
  message: Bytes,
  signature64: Bytes,
): Result<Bool, CryptoAsymError> {
  let operation = "p256EcdsaVerifyRaw"
  try requireLength(operation: operation, name: "signature64", value: signature64, length: 64)
  try requireBounded(operation: operation, name: "message", value: message)
  let symbols = try openCrypto()
  let =key = try p256PublicKeyFrom(
    symbols: symbols,
    point65: publicKey65,
    operation: operation,
    name: "publicKey65",
  )
  return verifyAndFree(
    symbols: symbols,
    key: key,
    scheme: Sha256Scheme,
    message: message,
    signature: derElement(
      tag: 48,
      content: bytes.concat(
        left: derUnsigned(magnitude: bytes.slice(of: signature64, from: 0, to: 32)),
        right: derUnsigned(magnitude: bytes.slice(of: signature64, from: 32, to: 64)),
      ),
    ),
    operation: operation,
  )
}

/// The 32-byte big-endian x coordinate shared by a secret and a peer's point.
export function p256Ecdh(
  secret32: Bytes,
  peerPublicKey65: Bytes,
): Result<Bytes, CryptoAsymError> {
  let operation = "p256Ecdh"
  let symbols = try openCrypto()
  let =peer = try p256PublicKeyFrom(
    symbols: symbols,
    point65: peerPublicKey65,
    operation: operation,
    name: "peerPublicKey65",
  )
  return match p256PrivateKey(symbols: symbols, secret32: secret32, operation: operation) {
    Err(error) => {
      freeKey(symbols: symbols, key: peer)
      produce Err(error)
    },
    Ok(=key) => deriveAndFree(symbols: symbols, key: key, peer: peer, operation: operation),
  }
}

function deriveAndFree(
  symbols: Symbols,
  key: =Key,
  peer: =Key,
  operation: String,
): Result<Bytes, CryptoAsymError> {
  return match allocate(capacity: 32) {
    BufferUnavailable => {
      freeKey(symbols: symbols, key: key)
      freeKey(symbols: symbols, key: peer)
      produce Err(failed(operation: operation, detail: "out of memory"))
    },
    BufferReady(=buffer) => {
      let Buffer(=storage, =reservation, capacity) = buffer
      let =newFn = keyContextNewFunction(of: symbols.keyContextNew)
      let =context = callKeyContextNew(fn: *newFn, key: *key, engine: nullEngine)
      endKeyContextNew(fn: newFn)
      let =initFn = deriveInitFunction(of: symbols.deriveInit)
      let =peerFn = derivePeerFunction(of: symbols.derivePeer)
      let =deriveFn = deriveFunction(of: symbols.derive)
      let =length = makeLength()
      setLength(of: *length, to: HostSize(value: capacity))
      let succeeded = !keyContextMissing(of: *context)
        && callDeriveInit(fn: *initFn, context: *context).value == 1
        && callDerivePeer(fn: *peerFn, context: *context, peer: *peer).value == 1
        && callDerive(fn: *deriveFn, context: *context, output: *storage, length: *length).value == 1
      let written = lengthValue(of: *length).value
      endLength(of: length)
      endDeriveInit(fn: initFn)
      endDerivePeer(fn: peerFn)
      endDerive(fn: deriveFn)
      let =freeFn = keyContextFreeFunction(of: symbols.keyContextFree)
      callKeyContextFree(fn: *freeFn, context: context)
      endKeyContextFree(fn: freeFn)
      freeKey(symbols: symbols, key: key)
      freeKey(symbols: symbols, key: peer)
      produce finishOutput(
        symbols: symbols,
        buffer: Buffer(storage: storage, reservation: reservation, capacity: capacity),
        succeeded: succeeded ? OutputWritten : OutputFailed,
        written: written,
        minimum: capacity,
        operation: operation,
        detail: "key agreement failed",
      )
    },
  }
}

function newCipherContext(symbols: Symbols): =CipherContext {
  let =fn = cipherContextNewFunction(of: symbols.cipherContextNew)
  let =context = callCipherContextNew(fn: *fn)
  endCipherContextNew(fn: fn)
  return context
}

function freeCipherContext(symbols: Symbols, context: =CipherContext): void {
  let =fn = cipherContextFreeFunction(of: symbols.cipherContextFree)
  callCipherContextFree(fn: *fn, context: context)
  endCipherContextFree(fn: fn)
  return void
}

function aes128Gcm(symbols: Symbols): CipherPointer {
  let =fn = cipherFunction(of: symbols.aes128Gcm)
  let cipher = callCipher(fn: *fn)
  endCipher(fn: fn)
  return cipher
}

function requireGcmInputs(
  operation: String,
  key16: Bytes,
  nonce12: Bytes,
  aad: Bytes,
): Result<void, CryptoAsymError> {
  try requireLength(operation: operation, name: "key16", value: key16, length: 16)
  try requireLength(operation: operation, name: "nonce12", value: nonce12, length: 12)
  return requireBounded(operation: operation, name: "aad", value: aad)
}

/// AES-128-GCM as `ciphertext || tag16`. A (key, nonce) pair must never seal
/// two different messages.
export function aes128GcmSeal(
  key16: Bytes,
  nonce12: Bytes,
  aad: Bytes,
  plaintext: Bytes,
): Result<Bytes, CryptoAsymError> {
  let operation = "aes128GcmSeal"
  try requireGcmInputs(
    operation: operation,
    key16: key16,
    nonce12: nonce12,
    aad: aad,
  )
  try requireBounded(
    operation: operation,
    name: "plaintext",
    value: plaintext,
  )
  let plaintextLength = bytes.length(of: plaintext)
  let symbols = try openCrypto()
  return match allocate(capacity: exactAdd(left: plaintextLength, right: 16)) {
    BufferUnavailable => Err(failed(operation: operation, detail: "out of memory")),
    BufferReady(=buffer) => {
      let Buffer(=storage, =reservation, capacity) = buffer
      let cipher = aes128Gcm(symbols: symbols)
      let =context = newCipherContext(symbols: symbols)
      let =initFn = cipherInitFunction(of: symbols.cipherInit)
      let =updateFn = cipherUpdateFunction(of: symbols.cipherUpdate)
      let =finalFn = cipherFinalFunction(of: symbols.cipherFinal)
      let =tagFn = cipherControlFunction(of: symbols.cipherControl)
      let =aadWritten = makeWritten()
      let =written = makeWritten()
      let =finalWritten = makeWritten()
      // GCM is a stream mode: update emits every byte and final none.
      let succeeded = !cipherContextMissing(of: *context)
        && callCipherInit(
          fn: *initFn,
          context: *context,
          cipher: cipher,
          engine: nullEngine,
          key: *key16,
          nonce: *nonce12,
          encrypting: CInt(value: 1),
        ).value == 1
        && callCipherAad(
          fn: *updateFn,
          context: *context,
          output: nullVoid,
          written: *aadWritten,
          input: *aad,
          length: CInt(value: bytes.length(of: aad)),
        ).value == 1
        && callCipherUpdate(
          fn: *updateFn,
          context: *context,
          output: *storage,
          written: *written,
          input: *plaintext,
          length: CInt(value: plaintextLength),
        ).value == 1
        && callCipherFinal(
          fn: *finalFn,
          context: *context,
          output: *storage atBytes plaintextLength,
          written: *finalWritten,
        ).value == 1
        && writtenValue(of: *written).value == plaintextLength
        && writtenValue(of: *finalWritten).value == 0
        && callCipherControl(
          fn: *tagFn,
          context: *context,
          command: CInt(value: controlGetTag),
          length: CInt(value: 16),
          tag: *storage atBytes plaintextLength,
        ).value == 1
      endWritten(of: aadWritten)
      endWritten(of: written)
      endWritten(of: finalWritten)
      endCipherInit(fn: initFn)
      endCipherUpdate(fn: updateFn)
      endCipherFinal(fn: finalFn)
      endCipherControl(fn: tagFn)
      freeCipherContext(symbols: symbols, context: context)
      produce finishOutput(
        symbols: symbols,
        buffer: Buffer(storage: storage, reservation: reservation, capacity: capacity),
        succeeded: succeeded ? OutputWritten : OutputFailed,
        written: capacity,
        minimum: capacity,
        operation: operation,
        detail: "encryption failed",
      )
    },
  }
}

/// The plaintext of `ciphertext || tag16`, only once its tag has verified.
export function aes128GcmOpen(
  key16: Bytes,
  nonce12: Bytes,
  aad: Bytes,
  ciphertextAndTag: Bytes,
): Result<Bytes, CryptoAsymError> {
  let operation = "aes128GcmOpen"
  try requireGcmInputs(
    operation: operation,
    key16: key16,
    nonce12: nonce12,
    aad: aad,
  )
  let plaintextLength = exactSub(left: bytes.length(of: ciphertextAndTag), right: 16)
  if (plaintextLength < 0 || plaintextLength > maximumInputBytes) {
    return Err(invalid(
      operation: operation,
      detail: "ciphertextAndTag must hold a 16-byte tag and at most 64 MiB of ciphertext",
    ))
  }
  let symbols = try openCrypto()
  // The tag follows the plaintext: OpenSSL takes it through a mutable pointer.
  return match allocate(capacity: exactAdd(left: plaintextLength, right: 16)) {
    BufferUnavailable => Err(failed(operation: operation, detail: "out of memory")),
    BufferReady(=buffer) => {
      let Buffer(=storage, =reservation, capacity) = buffer
      let cipher = aes128Gcm(symbols: symbols)
      let =context = newCipherContext(symbols: symbols)
      let =initFn = cipherInitFunction(of: symbols.cipherInit)
      let =updateFn = cipherUpdateFunction(of: symbols.cipherUpdate)
      let =finalFn = cipherFinalFunction(of: symbols.cipherFinal)
      let =tagFn = cipherControlFunction(of: symbols.cipherControl)
      let =aadWritten = makeWritten()
      let =written = makeWritten()
      let =finalWritten = makeWritten()
      hostCopyBytes(
        destination: *storage atBytes plaintextLength,
        source: *ciphertextAndTag atBytes plaintextLength,
        count: HostSize(value: 16),
      )
      let decrypted = !cipherContextMissing(of: *context)
        && callCipherInit(
          fn: *initFn,
          context: *context,
          cipher: cipher,
          engine: nullEngine,
          key: *key16,
          nonce: *nonce12,
          encrypting: CInt(value: 0),
        ).value == 1
        && callCipherControl(
          fn: *tagFn,
          context: *context,
          command: CInt(value: controlSetTag),
          length: CInt(value: 16),
          tag: *storage atBytes plaintextLength,
        ).value == 1
        && callCipherAad(
          fn: *updateFn,
          context: *context,
          output: nullVoid,
          written: *aadWritten,
          input: *aad,
          length: CInt(value: bytes.length(of: aad)),
        ).value == 1
        && callCipherUpdate(
          fn: *updateFn,
          context: *context,
          output: *storage,
          written: *written,
          input: *ciphertextAndTag,
          length: CInt(value: plaintextLength),
        ).value == 1
        && writtenValue(of: *written).value == plaintextLength
      // With every earlier step done, final fails only on a tag mismatch.
      let authenticated = decrypted
        && callCipherFinal(
          fn: *finalFn,
          context: *context,
          output: *storage atBytes plaintextLength,
          written: *finalWritten,
        ).value == 1
      endWritten(of: aadWritten)
      endWritten(of: written)
      endWritten(of: finalWritten)
      endCipherInit(fn: initFn)
      endCipherUpdate(fn: updateFn)
      endCipherFinal(fn: finalFn)
      endCipherControl(fn: tagFn)
      freeCipherContext(symbols: symbols, context: context)
      let =output = Buffer(storage: storage, reservation: reservation, capacity: capacity)
      if (decrypted && !authenticated) {
        discard(symbols: symbols, buffer: output)
        clearErrors(symbols: symbols)
        produce Err(CryptoAsymAuthenticationFailed)
      } else {
        produce finishOutput(
          symbols: symbols,
          buffer: output,
          succeeded: authenticated ? OutputWritten : OutputFailed,
          written: plaintextLength,
          minimum: plaintextLength,
          operation: operation,
          detail: "decryption failed",
        )
      }
    },
  }
}

/// An RFC 8291 `aes128gcm` message body for one subscription: `peerPublic65` is
/// its decoded `p256dh` key and `authSecret16` its decoded `auth` secret. Each
/// call uses a fresh salt and sender key.
///
/// The body is one RFC 8188 record, so the plaintext is at most 4078 bytes.
/// Push services need not accept bodies above 4096 bytes, which is 3993 bytes
/// of plaintext.
export function webPushEncryptAes128Gcm(
  peerPublic65: Bytes,
  authSecret16: Bytes,
  plaintext: Bytes,
): Result<Bytes, CryptoAsymError> {
  let operation = "webPushEncryptAes128Gcm"
  try requireLength(operation: operation, name: "authSecret16", value: authSecret16, length: 16)
  if (bytes.length(of: plaintext) > webPushMaximumPlaintext) {
    return Err(invalid(
      operation: operation,
      detail: "plaintext must be at most " + inspect(webPushMaximumPlaintext) + " bytes",
    ))
  }
  let salt16 = try randomBytes(operation: operation, count: 16)
  let localSecret32 = try freshP256Secret(operation: operation)
  return webPushEncryptWith(
    peerPublic65: peerPublic65,
    authSecret16: authSecret16,
    plaintext: plaintext,
    salt16: salt16,
    localSecret32: localSecret32,
  )
}

function webPushEncryptWith(
  peerPublic65: Bytes,
  authSecret16: Bytes,
  plaintext: Bytes,
  salt16: Bytes,
  localSecret32: Bytes,
): Result<Bytes, CryptoAsymError> {
  let shared = try p256Ecdh(secret32: localSecret32, peerPublicKey65: peerPublic65)
  let localPublic65 = try p256PublicKey(secret32: localSecret32)
  let terminator = bytes.u8(of: 0)
  let inputKey = try hkdfSha256(
    ikm: shared,
    salt: authSecret16,
    info: bytes.concatAll(chunks: [
      bytes.fromUtf8(of: "WebPush: info"),
      terminator,
      peerPublic65,
      localPublic65,
    ]),
    length: 32,
  )
  let contentKey = try hkdfSha256(
    ikm: inputKey,
    salt: salt16,
    info: bytes.concat(
      left: bytes.fromUtf8(of: "Content-Encoding: aes128gcm"),
      right: terminator,
    ),
    length: 16,
  )
  let nonce = try hkdfSha256(
    ikm: inputKey,
    salt: salt16,
    info: bytes.concat(left: bytes.fromUtf8(of: "Content-Encoding: nonce"), right: terminator),
    length: 12,
  )
  // 0x02 delimits the last (here the only) record, with no padding after it.
  let record = try aes128GcmSeal(
    key16: contentKey,
    nonce12: nonce,
    aad: bytes.empty,
    plaintext: bytes.concat(left: plaintext, right: bytes.u8(of: 2)),
  )
  return Ok(bytes.concatAll(chunks: [
    salt16,
    bytes.i32Be(of: webPushRecordSize),
    bytes.u8(of: 65),
    localPublic65,
    record,
  ]))
}

function randomBytes(operation: String, count: Int): Result<Bytes, CryptoAsymError> {
  return match random.bytes(count: count) {
    Ok(value) => Ok(value),
    Err(error) => Err(failed(operation: operation, detail: error.message)),
  }
}

/// Rejection sampling keeps the scalar uniform; a retry has probability 2^-32.
function freshP256Secret(operation: String): Result<Bytes, CryptoAsymError> {
  let candidate = try randomBytes(operation: operation, count: 32)
  return match p256ScalarRange(secret32: candidate) {
    ScalarInRange => Ok(candidate),
    ScalarOutOfRange => freshP256Secret(operation: operation),
  }
}

/// RSASSA-PKCS1-v1_5 with SHA-256 (JWS RS256) from the decoded big-endian `n`
/// and `e` of a JWK. Keys follow ring's RSA_PKCS1_2048_8192_SHA256: an odd
/// 2048- to 8192-bit modulus and an odd exponent from 3 to 2^33 - 1, both
/// without leading zeros.
export function rsaPkcs1v15Sha256Verify(
  modulusN: Bytes,
  exponentE: Bytes,
  message: Bytes,
  signature: Bytes,
): Result<Bool, CryptoAsymError> {
  let operation = "rsaPkcs1v15Sha256Verify"
  let modulusLength = bytes.length(of: modulusN)
  // 2048 bits is 256 bytes with the top bit set; 8192 bits is any 1024 bytes.
  if (
    modulusLength < 256
    || modulusLength > 1024
    || byteAt(of: modulusN, at: 0) == 0
    || (modulusLength == 256 && byteAt(of: modulusN, at: 0) < 128)
    || modulo(value: byteAt(of: modulusN, at: exactSub(left: modulusLength, right: 1)), divisor: 2) == 0
  ) {
    return Err(invalid(
      operation: operation,
      detail: "modulusN must be an odd 2048- to 8192-bit integer without leading zeros",
    ))
  }
  let exponentLength = bytes.length(of: exponentE)
  if (
    exponentLength < 1
    || exponentLength > 5
    || byteAt(of: exponentE, at: 0) == 0
    || (exponentLength == 5 && byteAt(of: exponentE, at: 0) > 1)
    || (exponentLength == 1 && byteAt(of: exponentE, at: 0) == 1)
    || modulo(value: byteAt(of: exponentE, at: exactSub(left: exponentLength, right: 1)), divisor: 2) == 0
  ) {
    return Err(invalid(
      operation: operation,
      detail: "exponentE must be an odd integer from 3 to 2^33 - 1 without leading zeros",
    ))
  }
  try requireLength(
    operation: operation,
    name: "signature",
    value: signature,
    length: modulusLength,
  )
  try requireBounded(operation: operation, name: "message", value: message)
  let publicKey = derElement(
    tag: 48,
    content: bytes.concat(
      left: derUnsigned(magnitude: modulusN),
      right: derUnsigned(magnitude: exponentE),
    ),
  )
  let symbols = try openCrypto()
  let =key = try decodeKey(
    symbols: symbols,
    decoder: symbols.decodePublic,
    prefix: bytes.empty,
    contents: derElement(
      tag: 48,
      content: bytes.concat(
        left: rsaAlgorithm,
        right: derElement(
          tag: 3,
          content: bytes.concat(left: bytes.u8(of: 0), right: publicKey),
        ),
      ),
    ),
    operation: operation,
    name: "RSA public key",
  )
  return verifyAndFree(
    symbols: symbols,
    key: key,
    scheme: Sha256Scheme,
    message: message,
    signature: signature,
    operation: operation,
  )
}

/// RFC 7914 scrypt. `n` is a power of two above 1, and `maxMem` bounds the
/// working memory in bytes (about 128 * n * r); a derivation that needs more
/// is an error.
export function scryptDerive(
  password: Bytes,
  salt: Bytes,
  n: Int,
  r: Int,
  p: Int,
  maxMem: Int,
  length: Int,
): Result<Bytes, CryptoAsymError> {
  let operation = "scryptDerive"
  if (n < 2 || oddPart(value: n) != 1) {
    return Err(invalid(operation: operation, detail: "n must be a power of two above 1"))
  }
  if (r < 1 || p < 1) {
    return Err(invalid(operation: operation, detail: "r and p must be at least 1"))
  }
  // OpenSSL would read 0 as its own 32 MiB default.
  if (maxMem < 1) {
    return Err(invalid(operation: operation, detail: "maxMem must be at least 1"))
  }
  if (length < 1 || length > maximumInputBytes) {
    return Err(invalid(operation: operation, detail: "length must be between 1 and 67108864"))
  }
  try requireBounded(operation: operation, name: "password", value: password)
  try requireBounded(operation: operation, name: "salt", value: salt)
  let passwordLength = bytes.length(of: password)
  let saltLength = bytes.length(of: salt)
  let symbols = try openCrypto()
  return match allocate(capacity: length) {
    BufferUnavailable => Err(failed(operation: operation, detail: "out of memory")),
    BufferReady(=buffer) => {
      let Buffer(=storage, =reservation, capacity) = buffer
      let =fn = scryptFunction(of: symbols.scrypt)
      let status = callScrypt(
        fn: *fn,
        password: *password,
        passwordLength: HostSize(value: passwordLength),
        salt: *salt,
        saltLength: HostSize(value: saltLength),
        n: HostU64(value: n),
        r: HostU64(value: r),
        p: HostU64(value: p),
        maxMem: HostU64(value: maxMem),
        output: *storage,
        length: HostSize(value: capacity),
      )
      endScrypt(fn: fn)
      produce finishOutput(
        symbols: symbols,
        buffer: Buffer(storage: storage, reservation: reservation, capacity: capacity),
        succeeded: status.value == 1 ? OutputWritten : OutputFailed,
        written: capacity,
        minimum: capacity,
        operation: operation,
        detail: "EVP_PBE_scrypt failed",
      )
    },
  }
}

/// `value` without its factors of two: 1 exactly when it is a power of two.
function oddPart(value: Int): Int {
  if (modulo(value: value, divisor: 2) != 0) {
    return value
  }
  return oddPart(value: quotient(value: value, divisor: 2))
}
