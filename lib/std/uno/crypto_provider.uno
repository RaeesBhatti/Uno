// POSIX cryptography provider implemented in Uno over the literal dl/OpenSSL
// ABIs. Nullable pointers exist only while opening a host resource. Every
// successfully opened library, context, BIO, key, and function symbol is then
// carried by an ordinary linear Uno owner until its explicit release.

import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:list" as list
import "uno:log" as log
import "uno:managed_storage" as managedStorage
import "uno:u32" as u32
import {
  type =Reservation,
  type =Storage,
  NullStorage,
  PresentStorage,
} from "uno:managed_storage"

export type ProviderError = ProviderError(message: String)

extern "<dlfcn.h>" for posix {
  type "int" as CInt(value: Int)
  type "size_t" as HostSize(value: Int)
  type "void *" as DynamicLibrary
  type "void *" as DynamicSymbol
  type "char *" as DynamicError

  constant "NULL" as nullDynamicLibrary: DynamicLibrary
  constant "NULL" as nullDynamicSymbol: DynamicSymbol
  constant "NULL" as nullDynamicError: DynamicError
  constant "RTLD_NOW" as loadImmediately: CInt
  constant "RTLD_LOCAL" as keepSymbolsLocal: CInt

  function "dlopen" as openDynamicLibrary(
    path: *String,
    mode: CInt,
  ): DynamicLibrary
  function "dlsym" as findDynamicSymbol(
    library: DynamicLibrary,
    name: *String,
  ): DynamicSymbol
  function "dlerror" as dynamicLoaderError(): DynamicError
  function "dlclose" as closeDynamicLibrary(
    library: DynamicLibrary,
  ): CInt
}

extern "<stdlib.h>" for posix {
  type "void *" as NullPointer

  constant "NULL" as nullPointer: NullPointer

  function "malloc" as allocateBytes(
    capacity: HostSize,
  ): =Storage
  function "free" as releaseBytes(
    storage: =Storage,
  ): void
}

extern "<string.h>" for posix {
  type "int" as FillByte(value: Int)
  type "void *" as StorageObservation
  function "memcpy" as copyBytes(
    destination: *Storage,
    source: *Bytes,
    count: HostSize,
  ): StorageObservation
  function "memset" as fillBytes(
    destination: *Storage,
    value: FillByte,
    count: HostSize,
  ): StorageObservation
}

// OpenSSL's public opaque tags are sufficient to state its exact pointer ABI;
// no OpenSSL headers, link-time dependency, or custom C declarations are
// required. The library is resolved with dlopen/dlsym at the point of use.
extern "<dlfcn.h>" for posix {
  type "struct bio_st *" as BioPointer
  type "struct evp_pkey_st *" as PublicKeyPointer
  type "struct evp_pkey_st **" as PublicKeyOutputPointer
  type "struct evp_md_ctx_st *" as DigestContextPointer
  type "struct evp_pkey_ctx_st **" as KeyContextOutputPointer
  type "struct evp_md_st const *" as DigestPointer
  type "struct evp_cipher_ctx_st *" as CipherContextPointer
  type "struct evp_cipher_st const *" as CipherPointer
  type "struct engine_st *" as EnginePointer
  type "unsigned char *" as MacOutputPointer
  type "unsigned int" as DigestLength(value: Int)

  constant "NULL" as nullPublicKeyOutput: PublicKeyOutputPointer
  constant "NULL" as nullBio: BioPointer
  constant "NULL" as nullPublicKey: PublicKeyPointer
  constant "NULL" as nullDigestContext: DigestContextPointer
  constant "NULL" as nullCipherContext: CipherContextPointer
  constant "NULL" as nullKeyContextOutput: KeyContextOutputPointer
  constant "NULL" as nullDigest: DigestPointer
  constant "NULL" as nullCipher: CipherPointer
  constant "NULL" as nullEngine: EnginePointer
  constant "NULL" as nullMacOutput: MacOutputPointer

  storage "int" as =WrittenStorage {
    zeroed as makeWritten(): =WrittenStorage
    get value as writtenValue(of: *WrittenStorage): CInt
    end as endWritten(of: =WrittenStorage): void
  }

  storage "unsigned int" as =DigestLengthStorage {
    zeroed as makeDigestLength(): =DigestLengthStorage
    get value as digestLengthValue(of: *DigestLengthStorage): DigestLength
    end as endDigestLength(of: =DigestLengthStorage): void
  }

  function type "struct bio_st *(*)(const void *, int)" as =BioNewFunction {
    symbol as bioNewFunction(of: DynamicSymbol): =BioNewFunction
    call as callBioNew(
      fn: *=BioNewFunction,
      contents: *Bytes,
      length: CInt,
    ): BioPointer
    end as endBioNewFunction(fn: =BioNewFunction): void
  }

  function type "int (*)(struct bio_st *)" as =BioFreeFunction {
    symbol as bioFreeFunction(of: DynamicSymbol): =BioFreeFunction
    call as callBioFree(
      fn: *=BioFreeFunction,
      bio: BioPointer,
    ): CInt
    end as endBioFreeFunction(fn: =BioFreeFunction): void
  }

  function type "size_t (*)(struct bio_st *)" as =BioPendingFunction {
    symbol as bioPendingFunction(of: DynamicSymbol): =BioPendingFunction
    call as callBioPending(
      fn: *=BioPendingFunction,
      bio: BioPointer,
    ): HostSize
    end as endBioPendingFunction(fn: =BioPendingFunction): void
  }

  function type "struct evp_pkey_st *(*)(struct bio_st *, struct evp_pkey_st **)" as =DecodePublicKeyFunction {
    symbol as decodePublicKeyFunction(
      of: DynamicSymbol,
    ): =DecodePublicKeyFunction
    call as callDecodePublicKey(
      fn: *=DecodePublicKeyFunction,
      bio: BioPointer,
      output: PublicKeyOutputPointer,
    ): PublicKeyPointer
    end as endDecodePublicKeyFunction(
      fn: =DecodePublicKeyFunction,
    ): void
  }

  function type "void (*)(struct evp_pkey_st *)" as =PublicKeyFreeFunction {
    symbol as publicKeyFreeFunction(
      of: DynamicSymbol,
    ): =PublicKeyFreeFunction
    call as callPublicKeyFree(
      fn: *=PublicKeyFreeFunction,
      key: PublicKeyPointer,
    ): void
    end as endPublicKeyFreeFunction(fn: =PublicKeyFreeFunction): void
  }

  function type "struct evp_md_ctx_st *(*)(void)" as =DigestContextNewFunction {
    symbol as digestContextNewFunction(
      of: DynamicSymbol,
    ): =DigestContextNewFunction
    call as callDigestContextNew(
      fn: *=DigestContextNewFunction,
    ): DigestContextPointer
    end as endDigestContextNewFunction(
      fn: =DigestContextNewFunction,
    ): void
  }

  function type "void (*)(struct evp_md_ctx_st *)" as =DigestContextFreeFunction {
    symbol as digestContextFreeFunction(
      of: DynamicSymbol,
    ): =DigestContextFreeFunction
    call as callDigestContextFree(
      fn: *=DigestContextFreeFunction,
      context: DigestContextPointer,
    ): void
    end as endDigestContextFreeFunction(
      fn: =DigestContextFreeFunction,
    ): void
  }

  function type "int (*)(struct evp_md_ctx_st *, struct evp_pkey_ctx_st **, struct evp_md_st const *, struct engine_st *, struct evp_pkey_st *)" as =DigestVerifyInitFunction {
    symbol as digestVerifyInitFunction(
      of: DynamicSymbol,
    ): =DigestVerifyInitFunction
    call as callDigestVerifyInit(
      fn: *=DigestVerifyInitFunction,
      context: DigestContextPointer,
      keyContext: KeyContextOutputPointer,
      digest: DigestPointer,
      engine: EnginePointer,
      key: PublicKeyPointer,
    ): CInt
    end as endDigestVerifyInitFunction(
      fn: =DigestVerifyInitFunction,
    ): void
  }

  function type "int (*)(struct evp_md_ctx_st *, const unsigned char *, size_t, const unsigned char *, size_t)" as =DigestVerifyFunction {
    symbol as digestVerifyFunction(
      of: DynamicSymbol,
    ): =DigestVerifyFunction
    call as callDigestVerify(
      fn: *=DigestVerifyFunction,
      context: DigestContextPointer,
      signature: *Bytes,
      signatureLength: HostSize,
      message: *Bytes,
      messageLength: HostSize,
    ): CInt
    end as endDigestVerifyFunction(fn: =DigestVerifyFunction): void
  }

  function type "struct evp_md_st const *(*)(void)" as =DigestAlgorithmFunction {
    symbol as digestAlgorithmFunction(
      of: DynamicSymbol,
    ): =DigestAlgorithmFunction
    call as callDigestAlgorithm(fn: *=DigestAlgorithmFunction): DigestPointer
    end as endDigestAlgorithmFunction(fn: =DigestAlgorithmFunction): void
  }

  // OpenSSL 3 EVP_Digest(3): one-shot digest with the default provider.
  function type "int (*)(const void *, size_t, unsigned char *, unsigned int *, struct evp_md_st const *, struct engine_st *)" as =OneShotDigestFunction {
    symbol as oneShotDigestFunction(
      of: DynamicSymbol,
    ): =OneShotDigestFunction
    call as callOneShotDigest(
      fn: *=OneShotDigestFunction,
      input: *Bytes,
      inputLength: HostSize,
      output: *Storage,
      written: *DigestLengthStorage,
      digest: DigestPointer,
      engine: EnginePointer,
    ): CInt
    end as endOneShotDigestFunction(fn: =OneShotDigestFunction): void
  }

  // OpenSSL 3 HMAC(3): the one-shot form returns `md` or NULL on failure.
  function type "unsigned char *(*)(struct evp_md_st const *, const void *, int, const unsigned char *, size_t, unsigned char *, unsigned int *)" as =OneShotHmacFunction {
    symbol as oneShotHmacFunction(of: DynamicSymbol): =OneShotHmacFunction
    call as callOneShotHmac(
      fn: *=OneShotHmacFunction,
      digest: DigestPointer,
      key: *Bytes,
      keyLength: CInt,
      input: *Bytes,
      inputLength: HostSize,
      output: *Storage,
      written: *DigestLengthStorage,
    ): MacOutputPointer
    end as endOneShotHmacFunction(fn: =OneShotHmacFunction): void
  }

  // OpenSSL 3 PKCS5_PBKDF2_HMAC(3): explicit byte lengths preserve NULs
  // and avoid the password's special passlen=-1 strlen convention.
  function type "int (*)(const char *, int, const unsigned char *, int, int, struct evp_md_st const *, int, unsigned char *)" as =Pbkdf2Function {
    symbol as pbkdf2Function(of: DynamicSymbol): =Pbkdf2Function
    call as callPbkdf2(
      fn: *=Pbkdf2Function,
      password: *Bytes,
      passwordLength: CInt,
      salt: *Bytes,
      saltLength: CInt,
      iterations: CInt,
      digest: DigestPointer,
      keyLength: CInt,
      output: *Storage,
    ): CInt
    end as endPbkdf2Function(fn: =Pbkdf2Function): void
  }

  function type "struct evp_cipher_ctx_st *(*)(void)" as =CipherContextNewFunction {
    symbol as cipherContextNewFunction(
      of: DynamicSymbol,
    ): =CipherContextNewFunction
    call as callCipherContextNew(
      fn: *=CipherContextNewFunction,
    ): CipherContextPointer
    end as endCipherContextNewFunction(
      fn: =CipherContextNewFunction,
    ): void
  }

  function type "void (*)(struct evp_cipher_ctx_st *)" as =CipherContextFreeFunction {
    symbol as cipherContextFreeFunction(
      of: DynamicSymbol,
    ): =CipherContextFreeFunction
    call as callCipherContextFree(
      fn: *=CipherContextFreeFunction,
      context: CipherContextPointer,
    ): void
    end as endCipherContextFreeFunction(
      fn: =CipherContextFreeFunction,
    ): void
  }

  function type "struct evp_cipher_st const *(*)(void)" as =Aes256GcmFunction {
    symbol as aes256GcmFunction(of: DynamicSymbol): =Aes256GcmFunction
    call as callAes256Gcm(fn: *=Aes256GcmFunction): CipherPointer
    end as endAes256GcmFunction(fn: =Aes256GcmFunction): void
  }

  function type "int (*)(struct evp_cipher_ctx_st *, struct evp_cipher_st const *, struct engine_st *, const unsigned char *, const unsigned char *)" as =CipherInitFunction {
    symbol as cipherInitFunction(of: DynamicSymbol): =CipherInitFunction
    call as callCipherAlgorithmInit(
      fn: *=CipherInitFunction,
      context: CipherContextPointer,
      cipher: CipherPointer,
      engine: EnginePointer,
      key: NullPointer,
      nonce: NullPointer,
    ): CInt
    call as callCipherKeyInit(
      fn: *=CipherInitFunction,
      context: CipherContextPointer,
      cipher: CipherPointer,
      engine: EnginePointer,
      key: *Bytes,
      nonce: *Bytes,
    ): CInt
    end as endCipherInitFunction(fn: =CipherInitFunction): void
  }

  function type "int (*)(struct evp_cipher_ctx_st *, unsigned char *, int *, const unsigned char *, int)" as =CipherUpdateFunction {
    symbol as cipherUpdateFunction(of: DynamicSymbol): =CipherUpdateFunction
    call as callCipherAadUpdate(
      fn: *=CipherUpdateFunction,
      context: CipherContextPointer,
      output: NullPointer,
      written: *WrittenStorage,
      input: *Bytes,
      inputLength: CInt,
    ): CInt
    call as callCipherDataUpdate(
      fn: *=CipherUpdateFunction,
      context: CipherContextPointer,
      output: *Storage,
      written: *WrittenStorage,
      input: *Bytes,
      inputLength: CInt,
    ): CInt
    end as endCipherUpdateFunction(fn: =CipherUpdateFunction): void
  }

  function type "int (*)(struct evp_cipher_ctx_st *, unsigned char *, int *)" as =CipherFinalFunction {
    symbol as cipherFinalFunction(of: DynamicSymbol): =CipherFinalFunction
    call as callCipherFinal(
      fn: *=CipherFinalFunction,
      context: CipherContextPointer,
      output: *Storage,
      written: *WrittenStorage,
    ): CInt
    end as endCipherFinalFunction(fn: =CipherFinalFunction): void
  }

  function type "int (*)(struct evp_cipher_ctx_st *, int, int, void *)" as =CipherControlFunction {
    symbol as cipherControlFunction(of: DynamicSymbol): =CipherControlFunction
    call as callCipherControlNull(
      fn: *=CipherControlFunction,
      context: CipherContextPointer,
      command: CInt,
      argument: CInt,
      pointer: NullPointer,
    ): CInt
    call as callCipherControlStorage(
      fn: *=CipherControlFunction,
      context: CipherContextPointer,
      command: CInt,
      argument: CInt,
      pointer: *Storage,
    ): CInt
    end as endCipherControlFunction(fn: =CipherControlFunction): void
  }
}

// Incremental EVP_MD_CTX digests (OpenSSL 3 EVP_DigestInit_ex(3)). HMAC pads
// live only in this zeroed host block and are erased before release.
extern "<dlfcn.h>" for posix {
  type "unsigned char" as KeyOctet(value: Int)

  storage "unsigned char" array as =KeyBlock {
    zeroed as allocateKeyBlock(capacity: Int): =KeyBlock
    get index as keyBlockByte(of: *KeyBlock, index: Int): KeyOctet
    set index as setKeyBlockByte(
      of: *KeyBlock,
      index: Int,
      value: KeyOctet,
    ): void
    end as releaseKeyBlock(of: =KeyBlock): void
  }

  function type "int (*)(struct evp_md_ctx_st *, struct evp_md_st const *, struct engine_st *)" as =DigestInitFunction {
    symbol as digestInitFunction(of: DynamicSymbol): =DigestInitFunction
    call as callDigestInit(
      fn: *=DigestInitFunction,
      context: DigestContextPointer,
      digest: DigestPointer,
      engine: EnginePointer,
    ): CInt
    end as endDigestInitFunction(fn: =DigestInitFunction): void
  }

  function type "int (*)(struct evp_md_ctx_st *, const void *, size_t)" as =DigestUpdateFunction {
    symbol as digestUpdateFunction(of: DynamicSymbol): =DigestUpdateFunction
    call as callDigestUpdate(
      fn: *=DigestUpdateFunction,
      context: DigestContextPointer,
      input: *Bytes,
      inputLength: HostSize,
    ): CInt
    call as callDigestUpdateBlock(
      fn: *=DigestUpdateFunction,
      context: DigestContextPointer,
      input: *KeyBlock,
      inputLength: HostSize,
    ): CInt
    end as endDigestUpdateFunction(fn: =DigestUpdateFunction): void
  }

  function type "int (*)(struct evp_md_ctx_st *, unsigned char *, unsigned int *)" as =DigestFinalFunction {
    symbol as digestFinalFunction(of: DynamicSymbol): =DigestFinalFunction
    call as callDigestFinal(
      fn: *=DigestFinalFunction,
      context: DigestContextPointer,
      output: *Storage,
      written: *DigestLengthStorage,
    ): CInt
    call as callDigestFinalBlock(
      fn: *=DigestFinalFunction,
      context: DigestContextPointer,
      output: *KeyBlock,
      written: *DigestLengthStorage,
    ): CInt
    end as endDigestFinalFunction(fn: =DigestFinalFunction): void
  }
}

extern "<string.h>" for posix {
  function "memcpy" as copyKeyBytes(
    destination: *KeyBlock,
    source: *Bytes,
    count: HostSize,
  ): StorageObservation
  function "memset" as fillKeyBlock(
    destination: *KeyBlock,
    value: FillByte,
    count: HostSize,
  ): StorageObservation
}

type =OwnedBuffer = OwnedBuffer(
  storage: =Storage,
  reservation: =Reservation,
  allocated: Int,
)
type =Bio = Bio(pointer: BioPointer)
type =PublicKey = PublicKey(pointer: PublicKeyPointer)
type =DigestContext = DigestContext(pointer: DigestContextPointer)
type =CipherContext = CipherContext(pointer: CipherContextPointer)

type AesSymbols = AesSymbols(
  contextNew: DynamicSymbol,
  contextFree: DynamicSymbol,
  cipher: DynamicSymbol,
  encryptInit: DynamicSymbol,
  encryptUpdate: DynamicSymbol,
  encryptFinal: DynamicSymbol,
  decryptInit: DynamicSymbol,
  decryptUpdate: DynamicSymbol,
  decryptFinal: DynamicSymbol,
  control: DynamicSymbol,
)

type VerifySymbols = VerifySymbols(
  bioNew: DynamicSymbol,
  bioFree: DynamicSymbol,
  bioPending: DynamicSymbol,
  decodeKey: DynamicSymbol,
  keyFree: DynamicSymbol,
  contextNew: DynamicSymbol,
  contextFree: DynamicSymbol,
  verifyInit: DynamicSymbol,
  verify: DynamicSymbol,
  sha256: DynamicSymbol,
)

type =AesProvider = AesProvider(
  library: DynamicLibrary,
  contextNew: =CipherContextNewFunction,
  contextFree: =CipherContextFreeFunction,
  cipher: =Aes256GcmFunction,
  encryptInit: =CipherInitFunction,
  encryptUpdate: =CipherUpdateFunction,
  encryptFinal: =CipherFinalFunction,
  decryptInit: =CipherInitFunction,
  decryptUpdate: =CipherUpdateFunction,
  decryptFinal: =CipherFinalFunction,
  control: =CipherControlFunction,
)

type =VerifyProvider = VerifyProvider(
  library: DynamicLibrary,
  bioNew: =BioNewFunction,
  bioFree: =BioFreeFunction,
  bioPending: =BioPendingFunction,
  decodeKey: =DecodePublicKeyFunction,
  keyFree: =PublicKeyFreeFunction,
  contextNew: =DigestContextNewFunction,
  contextFree: =DigestContextFreeFunction,
  verifyInit: =DigestVerifyInitFunction,
  verify: =DigestVerifyFunction,
  sha256: =DigestAlgorithmFunction,
)

type =Pbkdf2Provider = Pbkdf2Provider(
  library: DynamicLibrary,
  derive: =Pbkdf2Function,
  sha256: =DigestAlgorithmFunction,
)

type Pbkdf2Symbols = Pbkdf2Symbols(derive: DynamicSymbol, sha256: DynamicSymbol)

type DigestSymbols = DigestSymbols(
  digest: DynamicSymbol,
  hmac: DynamicSymbol,
  algorithm: DynamicSymbol,
)

type =DigestProvider = DigestProvider(
  library: DynamicLibrary,
  digest: =OneShotDigestFunction,
  hmac: =OneShotHmacFunction,
  algorithm: =DigestAlgorithmFunction,
)

type DigestInput =
  | Unkeyed(data: Bytes)
  | Keyed(key: Bytes, data: Bytes)

// The Linux soname comes first: once libcrypto is resident, glibc resolves it
// without a filesystem search, so each per-call open stays near 1 us. Absent
// names fail without side effects on either platform.
let cryptoCandidates: List<String> = [
  "libcrypto.so.3",
  "/opt/homebrew/opt/openssl@3/lib/libcrypto.3.dylib",
  "/opt/homebrew/lib/libcrypto.3.dylib",
  "/usr/local/opt/openssl@3/lib/libcrypto.3.dylib",
  "/usr/local/lib/libcrypto.3.dylib",
  "libcrypto.3.dylib",
  "libcrypto.dylib",
  "libcrypto.so",
]

function loaderMode(): CInt {
  return CInt(value: exactAdd(
    left: loadImmediately.value,
    right: keepSymbolsLocal.value,
    message: "crypto provider loader flags overflow",
  ))
}

function openLibrary(candidates: List<String>): Result<DynamicLibrary, ProviderError> {
  return match candidates {
    [] => Err(ProviderError(message: "OpenSSL libcrypto 3 is unavailable")),
    [candidate, ...rest] => {
      // dlerror state is thread-local. Clear stale state so this exact call's
      // outcome is the only one subsequently observed.
      clearDynamicLoaderError()
      let library = openDynamicLibrary(path: *candidate, mode: loaderMode())
      let failure = dynamicLoaderError()
      if (failure == nullDynamicError && library != nullDynamicLibrary) {
        produce Ok(library)
      } else if (library != nullDynamicLibrary) {
        let status = closeDynamicLibrary(library: library)
        if (status.value == 0) {
          produce openLibrary(candidates: rest)
        } else {
          produce panic(
            "dlclose failed for a live rejected OpenSSL provider candidate"
          )
        }
      } else {
        produce openLibrary(candidates: rest)
      }
    },
  }
}

function symbol(
  library: DynamicLibrary,
  name: String,
): Result<DynamicSymbol, ProviderError> {
  clearDynamicLoaderError()
  let found = findDynamicSymbol(library: library, name: *name)
  let failure = dynamicLoaderError()
  return if (failure == nullDynamicError && found != nullDynamicSymbol) {
    produce Ok(found)
  } else {
    produce Err(ProviderError(message: "OpenSSL libcrypto 3 is missing a required symbol"))
  }
}

function loadAesSymbols(library: DynamicLibrary): Result<AesSymbols, ProviderError> {
  return Ok(AesSymbols(
    contextNew: try symbol(library: library, name: "EVP_CIPHER_CTX_new"),
    contextFree: try symbol(library: library, name: "EVP_CIPHER_CTX_free"),
    cipher: try symbol(library: library, name: "EVP_aes_256_gcm"),
    encryptInit: try symbol(library: library, name: "EVP_EncryptInit_ex"),
    encryptUpdate: try symbol(library: library, name: "EVP_EncryptUpdate"),
    encryptFinal: try symbol(library: library, name: "EVP_EncryptFinal_ex"),
    decryptInit: try symbol(library: library, name: "EVP_DecryptInit_ex"),
    decryptUpdate: try symbol(library: library, name: "EVP_DecryptUpdate"),
    decryptFinal: try symbol(library: library, name: "EVP_DecryptFinal_ex"),
    control: try symbol(library: library, name: "EVP_CIPHER_CTX_ctrl"),
  ))
}

function openAesProvider(): Result<=AesProvider, ProviderError> {
  let library = try openLibrary(candidates: cryptoCandidates)
  return match loadAesSymbols(library: library) {
    Err(error) => {
      let status = closeDynamicLibrary(library: library)
      if (status.value == 0) {
        produce Err(error)
      } else {
        produce panic(
          "dlclose failed for a live OpenSSL provider after AES symbol loading failed"
        )
      }
    },
    Ok(symbols) => Ok(AesProvider(
      library: library,
      contextNew: cipherContextNewFunction(of: symbols.contextNew),
      contextFree: cipherContextFreeFunction(of: symbols.contextFree),
      cipher: aes256GcmFunction(of: symbols.cipher),
      encryptInit: cipherInitFunction(of: symbols.encryptInit),
      encryptUpdate: cipherUpdateFunction(of: symbols.encryptUpdate),
      encryptFinal: cipherFinalFunction(of: symbols.encryptFinal),
      decryptInit: cipherInitFunction(of: symbols.decryptInit),
      decryptUpdate: cipherUpdateFunction(of: symbols.decryptUpdate),
      decryptFinal: cipherFinalFunction(of: symbols.decryptFinal),
      control: cipherControlFunction(of: symbols.control),
    )),
  }
}

function loadVerifySymbols(
  library: DynamicLibrary,
): Result<VerifySymbols, ProviderError> {
  return Ok(VerifySymbols(
    bioNew: try symbol(library: library, name: "BIO_new_mem_buf"),
    bioFree: try symbol(library: library, name: "BIO_free"),
    bioPending: try symbol(library: library, name: "BIO_ctrl_pending"),
    decodeKey: try symbol(library: library, name: "d2i_PUBKEY_bio"),
    keyFree: try symbol(library: library, name: "EVP_PKEY_free"),
    contextNew: try symbol(library: library, name: "EVP_MD_CTX_new"),
    contextFree: try symbol(library: library, name: "EVP_MD_CTX_free"),
    verifyInit: try symbol(library: library, name: "EVP_DigestVerifyInit"),
    verify: try symbol(library: library, name: "EVP_DigestVerify"),
    sha256: try symbol(library: library, name: "EVP_sha256"),
  ))
}

function openVerifyProvider(): Result<=VerifyProvider, ProviderError> {
  let library = try openLibrary(candidates: cryptoCandidates)
  return match loadVerifySymbols(library: library) {
    Err(error) => {
      let status = closeDynamicLibrary(library: library)
      if (status.value == 0) {
        produce Err(error)
      } else {
        produce panic(
          "dlclose failed for a live OpenSSL provider after verification symbol loading failed"
        )
      }
    },
    Ok(symbols) => Ok(VerifyProvider(
      library: library,
      bioNew: bioNewFunction(of: symbols.bioNew),
      bioFree: bioFreeFunction(of: symbols.bioFree),
      bioPending: bioPendingFunction(of: symbols.bioPending),
      decodeKey: decodePublicKeyFunction(of: symbols.decodeKey),
      keyFree: publicKeyFreeFunction(of: symbols.keyFree),
      contextNew: digestContextNewFunction(of: symbols.contextNew),
      contextFree: digestContextFreeFunction(of: symbols.contextFree),
      verifyInit: digestVerifyInitFunction(of: symbols.verifyInit),
      verify: digestVerifyFunction(of: symbols.verify),
      sha256: digestAlgorithmFunction(of: symbols.sha256),
    )),
  }
}

function clearDynamicLoaderError(): void {
  let stale = dynamicLoaderError()
  if (stale == nullDynamicError) {
    return void
  }
  return void
}

function openPbkdf2Provider(): Result<=Pbkdf2Provider, ProviderError> {
  let library = try openLibrary(candidates: cryptoCandidates)
  let symbols = match symbol(library: library, name: "PKCS5_PBKDF2_HMAC") {
    Err(error) => Err(ProviderError(message: "PKCS5_PBKDF2_HMAC: " + error.message)),
    Ok(derive) => {
      produce match symbol(library: library, name: "EVP_sha256") {
        Err(error) => Err(ProviderError(message: "EVP_sha256: " + error.message)),
        Ok(digest) => Ok(Pbkdf2Symbols(derive: derive, sha256: digest)),
      }
    },
  }
  return match symbols {
    Err(error) => {
      let status = closeDynamicLibrary(library: library)
      if (status.value == 0) {
        produce Err(error)
      } else {
        produce panic("dlclose failed for a live OpenSSL provider after PBKDF2 symbol loading failed")
      }
    },
    Ok(symbols) => Ok(Pbkdf2Provider(
      library: library,
      derive: pbkdf2Function(of: symbols.derive),
      sha256: digestAlgorithmFunction(of: symbols.sha256),
    )),
  }
}

function releasePbkdf2Provider(provider: =Pbkdf2Provider): void {
  let Pbkdf2Provider(library, =derive, =sha256) = provider
  endPbkdf2Function(fn: derive)
  endDigestAlgorithmFunction(fn: sha256)
  let status = closeDynamicLibrary(library: library)
  if (status.value != 0) {
    return panic("dlclose failed for a live PBKDF2 OpenSSL provider")
  }
  return void
}

function releaseAesProvider(provider: =AesProvider): void {
  let AesProvider(
    library,
    =contextNew,
    =contextFree,
    =cipher,
    =encryptInit,
    =encryptUpdate,
    =encryptFinal,
    =decryptInit,
    =decryptUpdate,
    =decryptFinal,
    =control,
  ) = provider
  endCipherContextNewFunction(fn: contextNew)
  endCipherContextFreeFunction(fn: contextFree)
  endAes256GcmFunction(fn: cipher)
  endCipherInitFunction(fn: encryptInit)
  endCipherUpdateFunction(fn: encryptUpdate)
  endCipherFinalFunction(fn: encryptFinal)
  endCipherInitFunction(fn: decryptInit)
  endCipherUpdateFunction(fn: decryptUpdate)
  endCipherFinalFunction(fn: decryptFinal)
  endCipherControlFunction(fn: control)
  let status = closeDynamicLibrary(library: library)
  if (status.value != 0) {
    // dlclose failure leaves `library` live. Returning would lose the only
    // authority capable of retrying its cleanup, so this is a terminal
    // boundary rather than an ordinary ProviderError.
    return panic("dlclose failed for a live AES OpenSSL provider")
  }
  return void
}

function releaseVerifyProvider(provider: =VerifyProvider): void {
  let VerifyProvider(
    library,
    =bioNew,
    =bioFree,
    =bioPending,
    =decodeKey,
    =keyFree,
    =contextNew,
    =contextFree,
    =verifyInit,
    =verify,
    =sha256,
  ) = provider
  endBioNewFunction(fn: bioNew)
  endBioFreeFunction(fn: bioFree)
  endBioPendingFunction(fn: bioPending)
  endDecodePublicKeyFunction(fn: decodeKey)
  endPublicKeyFreeFunction(fn: keyFree)
  endDigestContextNewFunction(fn: contextNew)
  endDigestContextFreeFunction(fn: contextFree)
  endDigestVerifyInitFunction(fn: verifyInit)
  endDigestVerifyFunction(fn: verify)
  endDigestAlgorithmFunction(fn: sha256)
  let status = closeDynamicLibrary(library: library)
  if (status.value != 0) {
    // As above, continuing would silently abandon a still-live library.
    return panic("dlclose failed for a live signature OpenSSL provider")
  }
  return void
}

function allocateBuffer(capacity: Int): Result<=OwnedBuffer, ProviderError> {
  if (capacity < 0) {
    return panic("crypto provider received a negative buffer capacity")
  }
  let allocated = exactAdd(
    left: capacity,
    right: 1,
    message: "crypto provider buffer capacity overflow",
  )
  let =reservation = managedStorage.reserve(bytes: allocated)
  let =storage = allocateBytes(capacity: HostSize(value: allocated))
  return match managedStorage.observe(storage: storage) {
    NullStorage(=missing) => {
      releaseBytes(storage: missing)
      managedStorage.release(reservation: reservation)
      produce Err(ProviderError(message: "out of memory"))
    },
    PresentStorage(=present) => Ok(OwnedBuffer(
      storage: present,
      reservation: reservation,
      allocated: allocated,
    )),
  }
}

function releaseBuffer(buffer: =OwnedBuffer): void {
  let OwnedBuffer(=storage, =reservation, _) = buffer
  releaseBytes(storage: storage)
  managedStorage.release(reservation: reservation)
  return void
}

function freezeBuffer(buffer: =OwnedBuffer, initialized: Int): Bytes {
  let OwnedBuffer(=storage, =reservation, allocated) = buffer
  if (initialized < 0 || initialized >= allocated) {
    releaseBytes(storage: storage)
    managedStorage.release(reservation: reservation)
    return panic("crypto provider initialized bytes exceed allocation")
  }
  fillBytes(
    destination: *storage atBytes initialized,
    value: FillByte(value: 0),
    count: HostSize(value: 1),
  )
  return bytes.adoptStorage(
    storage: storage,
    initializedBytes: initialized,
    reservation: reservation,
  )
}

function providerFailure(
  operation: String,
  detail: String,
): ProviderError {
  return ProviderError(message: "crypto." + operation + ": " + detail)
}

function pbkdf2Failure(detail: String): ProviderError {
  let error = providerFailure(operation: "pbkdf2Sha256", detail: detail)
  log.error(message: error.message)
  return error
}

// The public crypto boundary validates these bounds too. Enforcing them at
// the literal C ABI keeps every Int representable by OpenSSL's signed int.
export function pbkdf2Sha256(
  password: Bytes,
  salt: Bytes,
  iterations: Int,
  keyLength: Int,
): Result<Bytes, ProviderError> {
  let passwordLength = bytes.length(of: password)
  let saltLength = bytes.length(of: salt)
  if (iterations < 1 || iterations > 1000000) {
    return Err(pbkdf2Failure(detail: "iterations must be between 1 and 1000000"))
  }
  if (keyLength < 1 || keyLength > 1024) {
    return Err(pbkdf2Failure(detail: "keyLength must be between 1 and 1024"))
  }
  if (passwordLength > 67108864 || saltLength > 67108864) {
    return Err(pbkdf2Failure(detail: "password and salt must each fit within 64 MiB"))
  }
  return match openPbkdf2Provider() {
    Err(error) => Err(pbkdf2Failure(detail: error.message)),
    Ok(=provider) => match allocateBuffer(capacity: keyLength) {
      Err(error) => {
        releasePbkdf2Provider(provider: provider)
        produce Err(pbkdf2Failure(detail: error.message))
      },
      Ok(=output) => {
        let Pbkdf2Provider(library, =derive, =sha256) = provider
        let digest = callDigestAlgorithm(fn: *sha256)
        if (digest == nullDigest) {
          releaseBuffer(buffer: output)
          releasePbkdf2Provider(provider: Pbkdf2Provider(
            library: library, derive: derive, sha256: sha256,
          ))
          produce Err(pbkdf2Failure(detail: "EVP_sha256 returned no SHA-256 digest"))
        } else {
          let OwnedBuffer(=storage, =reservation, allocated) = output
          let status = callPbkdf2(
            fn: *derive,
            password: *password,
            passwordLength: CInt(value: passwordLength),
            salt: *salt,
            saltLength: CInt(value: saltLength),
            iterations: CInt(value: iterations),
            digest: digest,
            keyLength: CInt(value: keyLength),
            output: *storage,
          )
          releasePbkdf2Provider(provider: Pbkdf2Provider(
            library: library, derive: derive, sha256: sha256,
          ))
          if (status.value != 1) {
            // Failed providers can have initialized a prefix. Erase it before
            // releasing host storage and its managed allocation reservation.
            fillBytes(destination: *storage, value: FillByte(value: 0), count: HostSize(value: allocated))
            releaseBytes(storage: storage)
            managedStorage.release(reservation: reservation)
            produce Err(pbkdf2Failure(detail: "PKCS5_PBKDF2_HMAC failed; check the host OpenSSL provider configuration"))
          } else {
            produce Ok(freezeBuffer(
              buffer: OwnedBuffer(storage: storage, reservation: reservation, allocated: allocated),
              initialized: keyLength,
            ))
          }
        }
      },
    },
  }
}

function finishAesFailure(
  provider: =AesProvider,
  operation: String,
  detail: String,
): Result<Bytes, ProviderError> {
  releaseAesProvider(provider: provider)
  return Err(providerFailure(operation: operation, detail: detail))
}

function loadDigestSymbols(
  library: DynamicLibrary,
  algorithm: String,
): Result<DigestSymbols, ProviderError> {
  let digest = try symbol(library: library, name: "EVP_Digest")
  let hmac = try symbol(library: library, name: "HMAC")
  let selected = try symbol(library: library, name: algorithm)
  return Ok(DigestSymbols(digest: digest, hmac: hmac, algorithm: selected))
}

function openDigestProvider(
  algorithm: String,
): Result<=DigestProvider, ProviderError> {
  let library = try openLibrary(candidates: cryptoCandidates)
  return match loadDigestSymbols(library: library, algorithm: algorithm) {
    Err(error) => {
      let status = closeDynamicLibrary(library: library)
      if (status.value == 0) {
        produce Err(error)
      } else {
        produce panic(
          "dlclose failed for a live OpenSSL provider after digest symbol loading failed"
        )
      }
    },
    Ok(symbols) => Ok(DigestProvider(
      library: library,
      digest: oneShotDigestFunction(of: symbols.digest),
      hmac: oneShotHmacFunction(of: symbols.hmac),
      algorithm: digestAlgorithmFunction(of: symbols.algorithm),
    )),
  }
}

function releaseDigestProvider(provider: =DigestProvider): void {
  let DigestProvider(library, =digest, =hmac, =algorithm) = provider
  endOneShotDigestFunction(fn: digest)
  endOneShotHmacFunction(fn: hmac)
  endDigestAlgorithmFunction(fn: algorithm)
  let status = closeDynamicLibrary(library: library)
  if (status.value != 0) {
    return panic("dlclose failed for a live digest OpenSSL provider")
  }
  return void
}

/// SHA-1 through OpenSSL's EVP_Digest. Callers own any portable fallback.
export function sha1(of: Bytes): Result<Bytes, ProviderError> {
  return digest(
    operation: "sha1",
    algorithm: "EVP_sha1",
    input: Unkeyed(data: of),
    outputLength: 20,
  )
}

/// SHA-256 through OpenSSL's EVP_Digest. Callers own any portable fallback.
export function sha256(of: Bytes): Result<Bytes, ProviderError> {
  return digest(
    operation: "sha256",
    algorithm: "EVP_sha256",
    input: Unkeyed(data: of),
    outputLength: 32,
  )
}

/// HMAC-SHA-256 through OpenSSL's one-shot HMAC. Callers own any portable
/// fallback.
export function hmacSha256(key: Bytes, data: Bytes): Result<Bytes, ProviderError> {
  return digest(
    operation: "hmacSha256",
    algorithm: "EVP_sha256",
    input: Keyed(key: key, data: data),
    outputLength: 32,
  )
}

// HMAC takes the key length as a C int. The public crypto boundary already
// limits keys and data to 64 MiB; repeating it here keeps the ABI exact.
function digest(
  operation: String,
  algorithm: String,
  input: DigestInput,
  outputLength: Int,
): Result<Bytes, ProviderError> {
  let oversized = match input {
    Unkeyed(data) => bytes.length(of: data) > 67108864,
    Keyed(key, data) => bytes.length(of: key) > 67108864 || bytes.length(of: data) > 67108864,
  }
  if (oversized) {
    return Err(providerFailure(
      operation: operation,
      detail: "key and data must each fit within 64 MiB",
    ))
  }
  return match openDigestProvider(algorithm: algorithm) {
    Err(error) => Err(providerFailure(operation: operation, detail: error.message)),
    Ok(=provider) => match allocateBuffer(capacity: outputLength) {
      Err(error) => {
        releaseDigestProvider(provider: provider)
        produce Err(providerFailure(operation: operation, detail: error.message))
      },
      Ok(=output) => {
        let DigestProvider(library, =oneShot, =hmac, =selectAlgorithm) = provider
        let OwnedBuffer(=storage, =reservation, allocated) = output
        let =written = makeDigestLength()
        let algorithmPointer = callDigestAlgorithm(fn: *selectAlgorithm)
        let succeeded = if (algorithmPointer == nullDigest) {
          produce false
        } else {
          produce match input {
            Unkeyed(data) => callOneShotDigest(
              fn: *oneShot,
              input: *data,
              inputLength: HostSize(value: bytes.length(of: data)),
              output: *storage,
              written: *written,
              digest: algorithmPointer,
              engine: nullEngine,
            ).value == 1,
            Keyed(key, data) => callOneShotHmac(
              fn: *hmac,
              digest: algorithmPointer,
              key: *key,
              keyLength: CInt(value: bytes.length(of: key)),
              input: *data,
              inputLength: HostSize(value: bytes.length(of: data)),
              output: *storage,
              written: *written,
            ) != nullMacOutput,
          }
        }
        let length = digestLengthValue(of: *written).value
        endDigestLength(of: written)
        releaseDigestProvider(provider: DigestProvider(
          library: library,
          digest: oneShot,
          hmac: hmac,
          algorithm: selectAlgorithm,
        ))
        if (succeeded && length == outputLength) {
          produce Ok(freezeBuffer(
            buffer: OwnedBuffer(storage: storage, reservation: reservation, allocated: allocated),
            initialized: outputLength,
          ))
        } else {
          // A failed MAC can leave a keyed prefix; erase before release.
          fillBytes(destination: *storage, value: FillByte(value: 0), count: HostSize(value: allocated))
          releaseBytes(storage: storage)
          managedStorage.release(reservation: reservation)
          produce Err(providerFailure(
            operation: operation,
            detail: "OpenSSL digest failed; check the host OpenSSL provider configuration",
          ))
        }
      },
    },
  }
}

function finishVerifyFailure(
  provider: =VerifyProvider,
  detail: String,
): Result<Bool, ProviderError> {
  releaseVerifyProvider(provider: provider)
  return Err(providerFailure(operation: "verifySignature", detail: detail))
}

function finishAesSuccess(
  provider: =AesProvider,
  value: Bytes,
): Result<Bytes, ProviderError> {
  releaseAesProvider(provider: provider)
  return Ok(value)
}

function finishVerifySuccess(
  provider: =VerifyProvider,
  value: Bool,
): Result<Bool, ProviderError> {
  releaseVerifyProvider(provider: provider)
  return Ok(value)
}

export function aes256GcmSeal(
  key: Bytes,
  nonce: Bytes,
  plaintext: Bytes,
  associatedData: Bytes,
): Result<Bytes, ProviderError> {
  let operation = "aes256GcmSeal"
  let plaintextLength = bytes.length(of: plaintext)
  let associatedDataLength = bytes.length(of: associatedData)
  if (bytes.length(of: key) != 32 || bytes.length(of: nonce) != 12) {
    return Err(providerFailure(
      operation: operation,
      detail: "invalid AES-256-GCM key or nonce length",
    ))
  }
  if (plaintextLength > 67108864 || associatedDataLength > 67108864) {
    return Err(providerFailure(
      operation: operation,
      detail: "plaintext and associatedData must each fit within 64 MiB",
    ))
  }
  return match openAesProvider() {
    Err(error) => Err(providerFailure(
      operation: operation,
      detail: error.message,
    )),
    Ok(=provider) => sealWithProvider(
      provider: provider,
      key: key,
      nonce: nonce,
      plaintext: plaintext,
      associatedData: associatedData,
      plaintextLength: plaintextLength,
      associatedDataLength: associatedDataLength,
    ),
  }
}

function sealWithProvider(
  provider: =AesProvider,
  key: Bytes,
  nonce: Bytes,
  plaintext: Bytes,
  associatedData: Bytes,
  plaintextLength: Int,
  associatedDataLength: Int,
): Result<Bytes, ProviderError> {
  return match allocateBuffer(capacity: plaintextLength) {
    Err(error) => finishAesFailure(
      provider: provider,
      operation: "aes256GcmSeal",
      detail: error.message,
    ),
    Ok(=ciphertext) => sealWithCiphertext(
      provider: provider,
      ciphertext: ciphertext,
      key: key,
      nonce: nonce,
      plaintext: plaintext,
      associatedData: associatedData,
      plaintextLength: plaintextLength,
      associatedDataLength: associatedDataLength,
    ),
  }
}

function sealWithCiphertext(
  provider: =AesProvider,
  ciphertext: =OwnedBuffer,
  key: Bytes,
  nonce: Bytes,
  plaintext: Bytes,
  associatedData: Bytes,
  plaintextLength: Int,
  associatedDataLength: Int,
): Result<Bytes, ProviderError> {
  return match allocateBuffer(capacity: 16) {
    Err(error) => {
      releaseBuffer(buffer: ciphertext)
      produce finishAesFailure(
        provider: provider,
        operation: "aes256GcmSeal",
        detail: error.message,
      )
    },
    Ok(=tag) => sealWithBuffers(
      provider: provider,
      ciphertext: ciphertext,
      tag: tag,
      key: key,
      nonce: nonce,
      plaintext: plaintext,
      associatedData: associatedData,
      plaintextLength: plaintextLength,
      associatedDataLength: associatedDataLength,
    ),
  }
}

function sealWithBuffers(
  provider: =AesProvider,
  ciphertext: =OwnedBuffer,
  tag: =OwnedBuffer,
  key: Bytes,
  nonce: Bytes,
  plaintext: Bytes,
  associatedData: Bytes,
  plaintextLength: Int,
  associatedDataLength: Int,
): Result<Bytes, ProviderError> {
  let operation = "aes256GcmSeal"
  let AesProvider(
    library,
    =contextNew,
    =contextFree,
    =cipher,
    =encryptInit,
    =encryptUpdate,
    =encryptFinal,
    =decryptInit,
    =decryptUpdate,
    =decryptFinal,
    =control,
  ) = provider
  let OwnedBuffer(
    =ciphertextStorage,
    =ciphertextReservation,
    ciphertextAllocated,
  ) = ciphertext
  let OwnedBuffer(=tagStorage, =tagReservation, tagAllocated) = tag
  let contextPointer = callCipherContextNew(fn: *contextNew)
  if (contextPointer == nullCipherContext) {
    releaseBytes(storage: ciphertextStorage)
    managedStorage.release(reservation: ciphertextReservation)
    releaseBytes(storage: tagStorage)
    managedStorage.release(reservation: tagReservation)
    return finishAesFailure(
      provider: AesProvider(
        library: library,
        contextNew: contextNew,
        contextFree: contextFree,
        cipher: cipher,
        encryptInit: encryptInit,
        encryptUpdate: encryptUpdate,
        encryptFinal: encryptFinal,
        decryptInit: decryptInit,
        decryptUpdate: decryptUpdate,
        decryptFinal: decryptFinal,
        control: control,
      ),
      operation: operation,
      detail: "cannot allocate cipher context",
    )
  }
  let =context = CipherContext(pointer: contextPointer)
  let CipherContext(rawContext) = context
  let cipherPointer = callAes256Gcm(fn: *cipher)
  let algorithmStatus = if (cipherPointer == nullCipher) {
    produce CInt(value: 0)
  } else {
    produce callCipherAlgorithmInit(
      fn: *encryptInit,
      context: rawContext,
      cipher: cipherPointer,
      engine: nullEngine,
      key: nullPointer,
      nonce: nullPointer,
    )
  }
  let ivStatus = if (algorithmStatus.value == 1) {
    produce callCipherControlNull(
      fn: *control,
      context: rawContext,
      command: CInt(value: 9),
      argument: CInt(value: 12),
      pointer: nullPointer,
    )
  } else {
    produce CInt(value: 0)
  }
  let keyStatus = if (ivStatus.value == 1) {
    produce callCipherKeyInit(
      fn: *encryptInit,
      context: rawContext,
      cipher: nullCipher,
      engine: nullEngine,
      key: *key,
      nonce: *nonce,
    )
  } else {
    produce CInt(value: 0)
  }
  let =aadWritten = makeWritten()
  let aadStatus = if (keyStatus.value == 1) {
    produce callCipherAadUpdate(
      fn: *encryptUpdate,
      context: rawContext,
      output: nullPointer,
      written: *aadWritten,
      input: *associatedData,
      inputLength: CInt(value: associatedDataLength),
    )
  } else {
    produce CInt(value: 0)
  }
  let =ciphertextWritten = makeWritten()
  let ciphertextStatus = if (aadStatus.value == 1) {
    produce callCipherDataUpdate(
      fn: *encryptUpdate,
      context: rawContext,
      output: *ciphertextStorage,
      written: *ciphertextWritten,
      input: *plaintext,
      inputLength: CInt(value: plaintextLength),
    )
  } else {
    produce CInt(value: 0)
  }
  let ciphertextLength = writtenValue(of: *ciphertextWritten).value
  let =finalWritten = makeWritten()
  let finalStatus = if (ciphertextStatus.value == 1) {
    produce callCipherFinal(
      fn: *encryptFinal,
      context: rawContext,
      output: *ciphertextStorage,
      written: *finalWritten,
    )
  } else {
    produce CInt(value: 0)
  }
  let finalLength = writtenValue(of: *finalWritten).value
  let tagStatus = if (
    finalStatus.value == 1
    && ciphertextLength == plaintextLength
    && finalLength == 0
  ) {
    produce callCipherControlStorage(
      fn: *control,
      context: rawContext,
      command: CInt(value: 16),
      argument: CInt(value: 16),
      pointer: *tagStorage,
    )
  } else {
    produce CInt(value: 0)
  }
  callCipherContextFree(fn: *contextFree, context: rawContext)
  endWritten(of: aadWritten)
  endWritten(of: ciphertextWritten)
  endWritten(of: finalWritten)
  let =afterProvider = AesProvider(
    library: library,
    contextNew: contextNew,
    contextFree: contextFree,
    cipher: cipher,
    encryptInit: encryptInit,
    encryptUpdate: encryptUpdate,
    encryptFinal: encryptFinal,
    decryptInit: decryptInit,
    decryptUpdate: decryptUpdate,
    decryptFinal: decryptFinal,
    control: control,
  )
  if (tagStatus.value != 1) {
    releaseBytes(storage: ciphertextStorage)
    managedStorage.release(reservation: ciphertextReservation)
    releaseBytes(storage: tagStorage)
    managedStorage.release(reservation: tagReservation)
    return finishAesFailure(
      provider: afterProvider,
      operation: operation,
      detail: "encryption failed",
    )
  }
  let encrypted = freezeBuffer(
    buffer: OwnedBuffer(
      storage: ciphertextStorage,
      reservation: ciphertextReservation,
      allocated: ciphertextAllocated,
    ),
    initialized: ciphertextLength,
  )
  let authenticationTag = freezeBuffer(
    buffer: OwnedBuffer(
      storage: tagStorage,
      reservation: tagReservation,
      allocated: tagAllocated,
    ),
    initialized: 16,
  )
  return finishAesSuccess(
    provider: afterProvider,
    value: bytes.concat(left: encrypted, right: authenticationTag),
  )
}

export function aes256GcmOpen(
  key: Bytes,
  nonce: Bytes,
  sealed: Bytes,
  associatedData: Bytes,
): Result<Bytes, ProviderError> {
  let operation = "aes256GcmOpen"
  let sealedLength = bytes.length(of: sealed)
  let associatedDataLength = bytes.length(of: associatedData)
  if (
    bytes.length(of: key) != 32
    || bytes.length(of: nonce) != 12
    || sealedLength < 16
  ) {
    return Err(providerFailure(
      operation: operation,
      detail: "invalid AES-256-GCM key, nonce, or sealed length",
    ))
  }
  if (sealedLength > 67108880 || associatedDataLength > 67108864) {
    return Err(providerFailure(
      operation: operation,
      detail: "sealed and associatedData exceed their 64 MiB bounds",
    ))
  }
  let ciphertextLength = exactAdd(
    left: sealedLength,
    right: -16,
    message: "sealed AES-GCM length underflow",
  )
  let ciphertextBytes = bytes.slice(of: sealed, from: 0, to: ciphertextLength)
  let tagBytes = bytes.slice(of: sealed, from: ciphertextLength, to: sealedLength)
  return match openAesProvider() {
    Err(error) => Err(providerFailure(
      operation: operation,
      detail: error.message,
    )),
    Ok(=provider) => openWithProvider(
      provider: provider,
      key: key,
      nonce: nonce,
      ciphertext: ciphertextBytes,
      tag: tagBytes,
      associatedData: associatedData,
      ciphertextLength: ciphertextLength,
      associatedDataLength: associatedDataLength,
    ),
  }
}

function openWithProvider(
  provider: =AesProvider,
  key: Bytes,
  nonce: Bytes,
  ciphertext: Bytes,
  tag: Bytes,
  associatedData: Bytes,
  ciphertextLength: Int,
  associatedDataLength: Int,
): Result<Bytes, ProviderError> {
  return match allocateBuffer(capacity: ciphertextLength) {
    Err(error) => finishAesFailure(
      provider: provider,
      operation: "aes256GcmOpen",
      detail: error.message,
    ),
    Ok(=plaintext) => openWithPlaintext(
      provider: provider,
      plaintext: plaintext,
      key: key,
      nonce: nonce,
      ciphertext: ciphertext,
      tag: tag,
      associatedData: associatedData,
      ciphertextLength: ciphertextLength,
      associatedDataLength: associatedDataLength,
    ),
  }
}

function openWithPlaintext(
  provider: =AesProvider,
  plaintext: =OwnedBuffer,
  key: Bytes,
  nonce: Bytes,
  ciphertext: Bytes,
  tag: Bytes,
  associatedData: Bytes,
  ciphertextLength: Int,
  associatedDataLength: Int,
): Result<Bytes, ProviderError> {
  return match allocateBuffer(capacity: 16) {
    Err(error) => {
      releaseBuffer(buffer: plaintext)
      produce finishAesFailure(
        provider: provider,
        operation: "aes256GcmOpen",
        detail: error.message,
      )
    },
    Ok(=tagStorage) => openWithBuffers(
      provider: provider,
      plaintext: plaintext,
      tagStorage: tagStorage,
      key: key,
      nonce: nonce,
      ciphertext: ciphertext,
      tag: tag,
      associatedData: associatedData,
      ciphertextLength: ciphertextLength,
      associatedDataLength: associatedDataLength,
    ),
  }
}

function openWithBuffers(
  provider: =AesProvider,
  plaintext: =OwnedBuffer,
  tagStorage: =OwnedBuffer,
  key: Bytes,
  nonce: Bytes,
  ciphertext: Bytes,
  tag: Bytes,
  associatedData: Bytes,
  ciphertextLength: Int,
  associatedDataLength: Int,
): Result<Bytes, ProviderError> {
  let operation = "aes256GcmOpen"
  let AesProvider(
    library,
    =contextNew,
    =contextFree,
    =cipher,
    =encryptInit,
    =encryptUpdate,
    =encryptFinal,
    =decryptInit,
    =decryptUpdate,
    =decryptFinal,
    =control,
  ) = provider
  let OwnedBuffer(
    =plaintextStorage,
    =plaintextReservation,
    plaintextAllocated,
  ) = plaintext
  let OwnedBuffer(=tagStoragePointer, =tagReservation, _) = tagStorage
  copyBytes(
    destination: *tagStoragePointer,
    source: *tag,
    count: HostSize(value: 16),
  )
  let contextPointer = callCipherContextNew(fn: *contextNew)
  if (contextPointer == nullCipherContext) {
    releaseBytes(storage: plaintextStorage)
    managedStorage.release(reservation: plaintextReservation)
    releaseBytes(storage: tagStoragePointer)
    managedStorage.release(reservation: tagReservation)
    return finishAesFailure(
      provider: AesProvider(
        library: library,
        contextNew: contextNew,
        contextFree: contextFree,
        cipher: cipher,
        encryptInit: encryptInit,
        encryptUpdate: encryptUpdate,
        encryptFinal: encryptFinal,
        decryptInit: decryptInit,
        decryptUpdate: decryptUpdate,
        decryptFinal: decryptFinal,
        control: control,
      ),
      operation: operation,
      detail: "cannot allocate cipher context",
    )
  }
  let =context = CipherContext(pointer: contextPointer)
  let CipherContext(rawContext) = context
  let cipherPointer = callAes256Gcm(fn: *cipher)
  let algorithmStatus = if (cipherPointer == nullCipher) {
    produce CInt(value: 0)
  } else {
    produce callCipherAlgorithmInit(
      fn: *decryptInit,
      context: rawContext,
      cipher: cipherPointer,
      engine: nullEngine,
      key: nullPointer,
      nonce: nullPointer,
    )
  }
  let ivStatus = if (algorithmStatus.value == 1) {
    produce callCipherControlNull(
      fn: *control,
      context: rawContext,
      command: CInt(value: 9),
      argument: CInt(value: 12),
      pointer: nullPointer,
    )
  } else {
    produce CInt(value: 0)
  }
  let keyStatus = if (ivStatus.value == 1) {
    produce callCipherKeyInit(
      fn: *decryptInit,
      context: rawContext,
      cipher: nullCipher,
      engine: nullEngine,
      key: *key,
      nonce: *nonce,
    )
  } else {
    produce CInt(value: 0)
  }
  let =aadWritten = makeWritten()
  let aadStatus = if (keyStatus.value == 1) {
    produce callCipherAadUpdate(
      fn: *decryptUpdate,
      context: rawContext,
      output: nullPointer,
      written: *aadWritten,
      input: *associatedData,
      inputLength: CInt(value: associatedDataLength),
    )
  } else {
    produce CInt(value: 0)
  }
  let =plaintextWritten = makeWritten()
  let plaintextStatus = if (aadStatus.value == 1) {
    produce callCipherDataUpdate(
      fn: *decryptUpdate,
      context: rawContext,
      output: *plaintextStorage,
      written: *plaintextWritten,
      input: *ciphertext,
      inputLength: CInt(value: ciphertextLength),
    )
  } else {
    produce CInt(value: 0)
  }
  let plaintextLength = writtenValue(of: *plaintextWritten).value
  let tagStatus = if (plaintextStatus.value == 1) {
    produce callCipherControlStorage(
      fn: *control,
      context: rawContext,
      command: CInt(value: 17),
      argument: CInt(value: 16),
      pointer: *tagStoragePointer,
    )
  } else {
    produce CInt(value: 0)
  }
  let =finalWritten = makeWritten()
  let finalStatus = if (tagStatus.value == 1) {
    produce callCipherFinal(
      fn: *decryptFinal,
      context: rawContext,
      output: *plaintextStorage,
      written: *finalWritten,
    )
  } else {
    produce CInt(value: 0)
  }
  let finalLength = writtenValue(of: *finalWritten).value
  callCipherContextFree(fn: *contextFree, context: rawContext)
  endWritten(of: aadWritten)
  endWritten(of: plaintextWritten)
  endWritten(of: finalWritten)
  releaseBytes(storage: tagStoragePointer)
  managedStorage.release(reservation: tagReservation)
  let =afterProvider = AesProvider(
    library: library,
    contextNew: contextNew,
    contextFree: contextFree,
    cipher: cipher,
    encryptInit: encryptInit,
    encryptUpdate: encryptUpdate,
    encryptFinal: encryptFinal,
    decryptInit: decryptInit,
    decryptUpdate: decryptUpdate,
    decryptFinal: decryptFinal,
    control: control,
  )
  if (
    finalStatus.value != 1
    || plaintextLength != ciphertextLength
    || finalLength != 0
  ) {
    releaseBytes(storage: plaintextStorage)
    managedStorage.release(reservation: plaintextReservation)
    return finishAesFailure(
      provider: afterProvider,
      operation: operation,
      detail: "authentication failed",
    )
  }
  let opened = freezeBuffer(
    buffer: OwnedBuffer(
      storage: plaintextStorage,
      reservation: plaintextReservation,
      allocated: plaintextAllocated,
    ),
    initialized: plaintextLength,
  )
  return finishAesSuccess(
    provider: afterProvider,
    value: opened,
  )
}

export function verifySignature(
  algorithm: String,
  subjectPublicKeyInfo: Bytes,
  message: Bytes,
  signature: Bytes,
): Result<Bool, ProviderError> {
  let keyLength = bytes.length(of: subjectPublicKeyInfo)
  let signatureLength = bytes.length(of: signature)
  if (bytes.length(of: message) > 67108864) {
    return Err(providerFailure(
      operation: "verifySignature",
      detail: "message exceeds 64 MiB",
    ))
  }
  if (
    algorithm == "ed25519"
    && (keyLength != 44 || signatureLength != 64)
  ) {
    return Err(providerFailure(
      operation: "verifySignature",
      detail: "malformed Ed25519 key or signature length",
    ))
  }
  if (
    algorithm == "ecdsa-p256-sha256"
    && (keyLength != 91 || signatureLength < 8 || signatureLength > 80)
  ) {
    return Err(providerFailure(
      operation: "verifySignature",
      detail: "malformed P-256 key or signature length",
    ))
  }
  if (algorithm != "ed25519" && algorithm != "ecdsa-p256-sha256") {
    return Err(providerFailure(
      operation: "verifySignature",
      detail: "unsupported signature algorithm",
    ))
  }
  return match openVerifyProvider() {
    Err(error) => Err(providerFailure(
      operation: "verifySignature",
      detail: error.message,
    )),
    Ok(=provider) => verifyWithProvider(
      provider: provider,
      algorithm: algorithm,
      subjectPublicKeyInfo: subjectPublicKeyInfo,
      message: message,
      signature: signature,
    ),
  }
}

function verifyWithProvider(
  provider: =VerifyProvider,
  algorithm: String,
  subjectPublicKeyInfo: Bytes,
  message: Bytes,
  signature: Bytes,
): Result<Bool, ProviderError> {
  let VerifyProvider(
    library,
    =bioNew,
    =bioFree,
    =bioPending,
    =decodeKey,
    =keyFree,
    =contextNew,
    =contextFree,
    =verifyInit,
    =verify,
    =sha256,
  ) = provider
  let bioPointer = callBioNew(
    fn: *bioNew,
    contents: *subjectPublicKeyInfo,
    length: CInt(value: bytes.length(of: subjectPublicKeyInfo)),
  )
  if (bioPointer == nullBio) {
    return finishVerifyFailure(
      provider: VerifyProvider(
        library: library,
        bioNew: bioNew,
        bioFree: bioFree,
        bioPending: bioPending,
        decodeKey: decodeKey,
        keyFree: keyFree,
        contextNew: contextNew,
        contextFree: contextFree,
        verifyInit: verifyInit,
        verify: verify,
        sha256: sha256,
      ),
      detail: "cannot allocate SubjectPublicKeyInfo reader",
    )
  }
  let =bio = Bio(pointer: bioPointer)
  let Bio(rawBio) = bio
  let publicKeyPointer = callDecodePublicKey(
    fn: *decodeKey,
    bio: rawBio,
    output: nullPublicKeyOutput,
  )
  let remaining = callBioPending(fn: *bioPending, bio: rawBio).value
  let bioReleaseStatus = callBioFree(fn: *bioFree, bio: rawBio)
  if (
    publicKeyPointer == nullPublicKey
    || remaining != 0
    || bioReleaseStatus.value != 1
  ) {
    if (publicKeyPointer != nullPublicKey) {
      callPublicKeyFree(fn: *keyFree, key: publicKeyPointer)
    }
    return finishVerifyFailure(
      provider: VerifyProvider(
        library: library,
        bioNew: bioNew,
        bioFree: bioFree,
        bioPending: bioPending,
        decodeKey: decodeKey,
        keyFree: keyFree,
        contextNew: contextNew,
        contextFree: contextFree,
        verifyInit: verifyInit,
        verify: verify,
        sha256: sha256,
      ),
      detail: if (bioReleaseStatus.value != 1) {
        produce "releasing the SubjectPublicKeyInfo reader failed"
      } else {
        produce "invalid SubjectPublicKeyInfo"
      },
    )
  }
  let =publicKey = PublicKey(pointer: publicKeyPointer)
  let contextPointer = callDigestContextNew(fn: *contextNew)
  if (contextPointer == nullDigestContext) {
    let PublicKey(rawKey) = publicKey
    callPublicKeyFree(fn: *keyFree, key: rawKey)
    return finishVerifyFailure(
      provider: VerifyProvider(
        library: library,
        bioNew: bioNew,
        bioFree: bioFree,
        bioPending: bioPending,
        decodeKey: decodeKey,
        keyFree: keyFree,
        contextNew: contextNew,
        contextFree: contextFree,
        verifyInit: verifyInit,
        verify: verify,
        sha256: sha256,
      ),
      detail: "cannot allocate verification context",
    )
  }
  let =context = DigestContext(pointer: contextPointer)
  let DigestContext(rawContext) = context
  let PublicKey(rawKey) = publicKey
  let digest = if (algorithm == "ecdsa-p256-sha256") {
    produce callDigestAlgorithm(fn: *sha256)
  } else {
    produce nullDigest
  }
  let initialized = callDigestVerifyInit(
    fn: *verifyInit,
    context: rawContext,
    keyContext: nullKeyContextOutput,
    digest: digest,
    engine: nullEngine,
    key: rawKey,
  )
  let providerSignature = if (
    algorithm == "ecdsa-p256-sha256"
    && bytes.length(of: signature) == 64
  ) {
    produce ecdsaRawToDer(raw: signature)
  } else {
    produce signature
  }
  let verified = if (initialized.value == 1) {
    produce callDigestVerify(
      fn: *verify,
      context: rawContext,
      signature: *providerSignature,
      signatureLength: HostSize(value: bytes.length(of: providerSignature)),
      message: *message,
      messageLength: HostSize(value: bytes.length(of: message)),
    )
  } else {
    produce CInt(value: -1)
  }
  callDigestContextFree(fn: *contextFree, context: rawContext)
  callPublicKeyFree(fn: *keyFree, key: rawKey)
  let =afterProvider = VerifyProvider(
    library: library,
    bioNew: bioNew,
    bioFree: bioFree,
    bioPending: bioPending,
    decodeKey: decodeKey,
    keyFree: keyFree,
    contextNew: contextNew,
    contextFree: contextFree,
    verifyInit: verifyInit,
    verify: verify,
    sha256: sha256,
  )
  return if (
    initialized.value != 1
    || verified.value < 0
    || verified.value > 1
  ) {
    produce finishVerifyFailure(
      provider: afterProvider,
      detail: "crypto provider rejected the input",
    )
  } else {
    produce finishVerifySuccess(
      provider: afterProvider,
      value: verified.value == 1,
    )
  }
}

function ecdsaRawToDer(raw: Bytes): Bytes {
  if (bytes.length(of: raw) != 64) {
    return panic("ECDSA raw signature must contain exactly two 32-byte scalars")
  }
  let r = derInteger(raw: raw, start: 0)
  let s = derInteger(raw: raw, start: 32)
  let contents = bytes.concat(left: r, right: s)
  return bytes.concat(
    left: bytes.fromIntList(of: [48, bytes.length(of: contents)]),
    right: contents,
  )
}

function derInteger(raw: Bytes, start: Int): Bytes {
  let end = exactAdd(
    left: start,
    right: 32,
    message: "ECDSA scalar end overflow",
  )
  let first = firstDerScalarByte(
    raw: raw,
    at: start,
    final: exactAdd(
      left: end,
      right: -1,
      message: "ECDSA scalar final index underflow",
    ),
  )
  let scalar = bytes.slice(of: raw, from: first, to: end)
  let firstByte = match bytes.readU8(of: scalar, at: 0) {
    Ok(value) => value,
    Err(_) => panic("ECDSA scalar unexpectedly empty"),
  }
  let unsignedScalar = if (firstByte >= 128) {
    produce bytes.concat(left: bytes.fromIntList(of: [0]), right: scalar)
  } else {
    produce scalar
  }
  return bytes.concat(
    left: bytes.fromIntList(of: [2, bytes.length(of: unsignedScalar)]),
    right: unsignedScalar,
  )
}

function firstDerScalarByte(raw: Bytes, at: Int, final: Int): Int {
  if (at >= final) {
    return final
  }
  return match bytes.readU8(of: raw, at: at) {
    Err(_) => panic("ECDSA scalar index invariant"),
    Ok(value) => if (value == 0) {
      produce firstDerScalarByte(
        raw: raw,
        at: exactAdd(
          left: at,
          right: 1,
          message: "ECDSA scalar index overflow",
        ),
        final: final,
      )
    } else {
      produce at
    },
  }
}

function exactAdd(left: Int, right: Int, message: String): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => panic(message),
  }
}

// Streaming providers. Each stream owns one dlopen handle and its live
// EVP contexts until exactly one terminal call (finish, abort, or a failed
// step) frees every context and closes the handle.

export type DigestStreamKind =
  | StreamSha1
  | StreamSha256
  | StreamHmacSha256(key: Bytes)

type DigestStreamSymbols = DigestStreamSymbols(
  contextNew: DynamicSymbol,
  contextFree: DynamicSymbol,
  init: DynamicSymbol,
  update: DynamicSymbol,
  final: DynamicSymbol,
  algorithm: DynamicSymbol,
)

type =DigestFunctions = DigestFunctions(
  contextFree: =DigestContextFreeFunction,
  update: =DigestUpdateFunction,
  final: =DigestFinalFunction,
)

/// A live incremental SHA-1/SHA-256 digest or HMAC-SHA-256. HMAC keeps a
/// second context already primed with the outer pad, so no key material is
/// retained outside OpenSSL after `startDigestStream` returns.
export type =DigestStream = DigestStream(
  private library: DynamicLibrary,
  private functions: =DigestFunctions,
  private inner: DigestContextPointer,
  private outer: DigestContextPointer,
  private outputLength: Int,
)

function closeProviderLibrary(library: DynamicLibrary, message: String): void {
  let status = closeDynamicLibrary(library: library)
  if (status.value != 0) {
    // dlclose failure leaves `library` live; returning would abandon the
    // only authority capable of retrying its cleanup.
    return panic(message)
  }
  return void
}

function loadDigestStreamSymbols(
  library: DynamicLibrary,
  algorithm: String,
): Result<DigestStreamSymbols, ProviderError> {
  let contextNew = try symbol(library: library, name: "EVP_MD_CTX_new")
  let contextFree = try symbol(library: library, name: "EVP_MD_CTX_free")
  let init = try symbol(library: library, name: "EVP_DigestInit_ex")
  let update = try symbol(library: library, name: "EVP_DigestUpdate")
  let final = try symbol(library: library, name: "EVP_DigestFinal_ex")
  let selected = try symbol(library: library, name: algorithm)
  return Ok(DigestStreamSymbols(
    contextNew: contextNew,
    contextFree: contextFree,
    init: init,
    update: update,
    final: final,
    algorithm: selected,
  ))
}

function digestStreamOperation(kind: DigestStreamKind): String {
  return match kind {
    StreamSha1 => "sha1Start",
    StreamSha256 => "sha256Start",
    StreamHmacSha256(_) => "hmacSha256Start",
  }
}

export function startDigestStream(
  kind: DigestStreamKind,
): Result<=DigestStream, ProviderError> {
  let operation = digestStreamOperation(kind: kind)
  let algorithm = match kind {
    StreamSha1 => "EVP_sha1",
    _ => "EVP_sha256",
  }
  return match openLibrary(candidates: cryptoCandidates) {
    Err(error) => Err(providerFailure(operation: operation, detail: error.message)),
    Ok(library) => match loadDigestStreamSymbols(library: library, algorithm: algorithm) {
      Err(error) => {
        closeProviderLibrary(
          library: library,
          message: "dlclose failed for a live OpenSSL provider after digest stream symbol loading failed",
        )
        produce Err(providerFailure(operation: operation, detail: error.message))
      },
      Ok(symbols) => primeDigestStream(
        library: library,
        symbols: symbols,
        kind: kind,
        operation: operation,
      ),
    },
  }
}

function primeDigestStream(
  library: DynamicLibrary,
  symbols: DigestStreamSymbols,
  kind: DigestStreamKind,
  operation: String,
): Result<=DigestStream, ProviderError> {
  let =contextNew = digestContextNewFunction(of: symbols.contextNew)
  let =init = digestInitFunction(of: symbols.init)
  let =selectAlgorithm = digestAlgorithmFunction(of: symbols.algorithm)
  let algorithm = callDigestAlgorithm(fn: *selectAlgorithm)
  endDigestAlgorithmFunction(fn: selectAlgorithm)
  let =contextFree = digestContextFreeFunction(of: symbols.contextFree)
  let keyed = match kind {
    StreamHmacSha256(_) => true,
    _ => false,
  }
  let inner = if (algorithm == nullDigest) {
    produce nullDigestContext
  } else {
    produce callDigestContextNew(fn: *contextNew)
  }
  let outer = if (keyed && inner != nullDigestContext) {
    produce callDigestContextNew(fn: *contextNew)
  } else {
    produce nullDigestContext
  }
  endDigestContextNewFunction(fn: contextNew)
  let innerReady = if (inner != nullDigestContext) {
    produce callDigestInit(
      fn: *init,
      context: inner,
      digest: algorithm,
      engine: nullEngine,
    ).value == 1
  } else {
    produce false
  }
  let outerReady = if (!keyed) {
    produce innerReady
  } else if (innerReady && outer != nullDigestContext) {
    produce callDigestInit(
      fn: *init,
      context: outer,
      digest: algorithm,
      engine: nullEngine,
    ).value == 1
  } else {
    produce false
  }
  let =stream = DigestStream(
    library: library,
    functions: DigestFunctions(
      contextFree: contextFree,
      update: digestUpdateFunction(of: symbols.update),
      final: digestFinalFunction(of: symbols.final),
    ),
    inner: inner,
    outer: outer,
    outputLength: match kind {
      StreamSha1 => 20,
      _ => 32,
    },
  )
  if (!outerReady) {
    endDigestInitFunction(fn: init)
    releaseDigestStream(stream: stream)
    return Err(providerFailure(
      operation: operation,
      detail: "cannot initialize OpenSSL digest context",
    ))
  }
  return match kind {
    StreamHmacSha256(key) => keyHmacStream(
      stream: stream,
      init: init,
      algorithm: algorithm,
      key: key,
    ),
    _ => {
      endDigestInitFunction(fn: init)
      produce Ok(stream)
    },
  }
}

// RFC 2104: K' = K (zero-padded) or SHA-256(K) when longer than one block;
// inner = SHA-256((K' ^ ipad) || message), outer = SHA-256((K' ^ opad) || inner).
function keyHmacStream(
  stream: =DigestStream,
  init: =DigestInitFunction,
  algorithm: DigestPointer,
  key: Bytes,
): Result<=DigestStream, ProviderError> {
  let DigestStream(library, =functions, inner, outer, outputLength) = stream
  let DigestFunctions(=contextFree, =update, =final) = functions
  let keyLength = bytes.length(of: key)
  let =block = allocateKeyBlock(capacity: 64)
  let keyed = if (keyLength > 64) {
    let hashed = callDigestUpdate(
      fn: *update,
      context: inner,
      input: *key,
      inputLength: HostSize(value: keyLength),
    ).value == 1
    let =written = makeDigestLength()
    let finished = if (hashed) {
      produce callDigestFinalBlock(
        fn: *final,
        context: inner,
        output: *block,
        written: *written,
      ).value == 1
    } else {
      produce false
    }
    let length = digestLengthValue(of: *written).value
    endDigestLength(of: written)
    produce if (finished && length == 32) {
      produce callDigestInit(
        fn: *init,
        context: inner,
        digest: algorithm,
        engine: nullEngine,
      ).value == 1
    } else {
      produce false
    }
  } else {
    if (keyLength > 0) {
      copyKeyBytes(
        destination: *block,
        source: *key,
        count: HostSize(value: keyLength),
      )
    }
    produce true
  }
  endDigestInitFunction(fn: init)
  let =innerPad = xorKeyBlock(block: block, pad: 0x36, at: 0)
  let innerPrimed = if (keyed) {
    produce callDigestUpdateBlock(
      fn: *update,
      context: inner,
      input: *innerPad,
      inputLength: HostSize(value: 64),
    ).value == 1
  } else {
    produce false
  }
  // 0x36 ^ 0x6a == 0x5c turns the inner pad into the outer pad in place.
  let =outerPad = xorKeyBlock(block: innerPad, pad: 0x6a, at: 0)
  let outerPrimed = if (innerPrimed) {
    produce callDigestUpdateBlock(
      fn: *update,
      context: outer,
      input: *outerPad,
      inputLength: HostSize(value: 64),
    ).value == 1
  } else {
    produce false
  }
  fillKeyBlock(
    destination: *outerPad,
    value: FillByte(value: 0),
    count: HostSize(value: 64),
  )
  releaseKeyBlock(of: outerPad)
  let =primed = DigestStream(
    library: library,
    functions: DigestFunctions(contextFree: contextFree, update: update, final: final),
    inner: inner,
    outer: outer,
    outputLength: outputLength,
  )
  if (!outerPrimed) {
    releaseDigestStream(stream: primed)
    return Err(providerFailure(
      operation: "hmacSha256Start",
      detail: "cannot key OpenSSL HMAC-SHA-256 contexts",
    ))
  }
  return Ok(primed)
}

function xorKeyBlock(block: =KeyBlock, pad: Int, at: Int): =KeyBlock {
  if (at == 64) {
    return block
  }
  let current = keyBlockByte(of: *block, index: at).value
  setKeyBlockByte(
    of: *block,
    index: at,
    value: KeyOctet(value: xorOctet(left: current, right: pad)),
  )
  return xorKeyBlock(
    block: block,
    pad: pad,
    at: exactAdd(left: at, right: 1, message: "HMAC pad index overflow"),
  )
}

function xorOctet(left: Int, right: Int): Int {
  return match u32.fromInt(of: left) {
    Err(_) => panic("HMAC pad byte outside U32 range"),
    Ok(leftWord) => match u32.fromInt(of: right) {
      Err(_) => panic("HMAC pad constant outside U32 range"),
      Ok(rightWord) => u32.toInt(of: u32.bitXor(left: leftWord, right: rightWord)),
    },
  }
}

function releaseDigestStream(stream: =DigestStream): void {
  let DigestStream(library, =functions, inner, outer, _) = stream
  let DigestFunctions(=contextFree, =update, =final) = functions
  if (inner != nullDigestContext) {
    callDigestContextFree(fn: *contextFree, context: inner)
  }
  if (outer != nullDigestContext) {
    callDigestContextFree(fn: *contextFree, context: outer)
  }
  endDigestContextFreeFunction(fn: contextFree)
  endDigestUpdateFunction(fn: update)
  endDigestFinalFunction(fn: final)
  closeProviderLibrary(
    library: library,
    message: "dlclose failed for a live digest stream OpenSSL provider",
  )
  return void
}

/// EVP_DigestUpdate takes a size_t length, so chunks need no 64 MiB bound.
/// A failed update frees the stream and returns the error.
export function updateDigestStream(
  stream: =DigestStream,
  chunk: Bytes,
): Result<=DigestStream, ProviderError> {
  let length = bytes.length(of: chunk)
  if (length == 0) {
    return Ok(stream)
  }
  let DigestStream(library, =functions, inner, outer, outputLength) = stream
  let DigestFunctions(=contextFree, =update, =final) = functions
  let status = callDigestUpdate(
    fn: *update,
    context: inner,
    input: *chunk,
    inputLength: HostSize(value: length),
  )
  let =updated = DigestStream(
    library: library,
    functions: DigestFunctions(contextFree: contextFree, update: update, final: final),
    inner: inner,
    outer: outer,
    outputLength: outputLength,
  )
  if (status.value != 1) {
    releaseDigestStream(stream: updated)
    return Err(providerFailure(
      operation: "digestUpdate",
      detail: "OpenSSL EVP_DigestUpdate failed",
    ))
  }
  return Ok(updated)
}

export function finishDigestStream(
  stream: =DigestStream,
): Result<Bytes, ProviderError> {
  let DigestStream(library, =functions, inner, outer, outputLength) = stream
  return match allocateBuffer(capacity: outputLength) {
    Err(error) => {
      releaseDigestStream(stream: DigestStream(
        library: library,
        functions: functions,
        inner: inner,
        outer: outer,
        outputLength: outputLength,
      ))
      produce Err(providerFailure(operation: "digestFinish", detail: error.message))
    },
    Ok(=output) => {
      let OwnedBuffer(=storage, =reservation, allocated) = output
      let DigestFunctions(=contextFree, =update, =final) = functions
      let =written = makeDigestLength()
      let finished = if (outer == nullDigestContext) {
        produce callDigestFinal(
          fn: *final,
          context: inner,
          output: *storage,
          written: *written,
        ).value == 1
      } else {
        let =innerDigest = allocateKeyBlock(capacity: 32)
        let =innerWritten = makeDigestLength()
        let innerFinished = callDigestFinalBlock(
          fn: *final,
          context: inner,
          output: *innerDigest,
          written: *innerWritten,
        ).value == 1
        let innerLength = digestLengthValue(of: *innerWritten).value
        endDigestLength(of: innerWritten)
        let outerUpdated = if (innerFinished && innerLength == 32) {
          produce callDigestUpdateBlock(
            fn: *update,
            context: outer,
            input: *innerDigest,
            inputLength: HostSize(value: 32),
          ).value == 1
        } else {
          produce false
        }
        fillKeyBlock(
          destination: *innerDigest,
          value: FillByte(value: 0),
          count: HostSize(value: 32),
        )
        releaseKeyBlock(of: innerDigest)
        produce if (outerUpdated) {
          produce callDigestFinal(
            fn: *final,
            context: outer,
            output: *storage,
            written: *written,
          ).value == 1
        } else {
          produce false
        }
      }
      let length = digestLengthValue(of: *written).value
      endDigestLength(of: written)
      releaseDigestStream(stream: DigestStream(
        library: library,
        functions: DigestFunctions(contextFree: contextFree, update: update, final: final),
        inner: inner,
        outer: outer,
        outputLength: outputLength,
      ))
      if (finished && length == outputLength) {
        produce Ok(freezeBuffer(
          buffer: OwnedBuffer(storage: storage, reservation: reservation, allocated: allocated),
          initialized: outputLength,
        ))
      } else {
        fillBytes(destination: *storage, value: FillByte(value: 0), count: HostSize(value: allocated))
        releaseBytes(storage: storage)
        managedStorage.release(reservation: reservation)
        produce Err(providerFailure(
          operation: "digestFinish",
          detail: "OpenSSL EVP_DigestFinal_ex failed",
        ))
      }
    },
  }
}

export function abortDigestStream(stream: =DigestStream): void {
  releaseDigestStream(stream: stream)
  return void
}

// AES-256-GCM streams (OpenSSL 3 EVP_EncryptInit_ex(3), GCM mode section).
// One EVP_CIPHER_CTX per stream; EVP_CIPHER_CTX_free cleanses the key
// schedule. Each update is one C-int-bounded call; the running total is
// held to the NIST SP 800-38D per-invocation plaintext limit.

type GcmSymbols = GcmSymbols(
  contextNew: DynamicSymbol,
  contextFree: DynamicSymbol,
  cipher: DynamicSymbol,
  init: DynamicSymbol,
  update: DynamicSymbol,
  final: DynamicSymbol,
  control: DynamicSymbol,
)

type =GcmFunctions = GcmFunctions(
  contextFree: =CipherContextFreeFunction,
  update: =CipherUpdateFunction,
  final: =CipherFinalFunction,
  control: =CipherControlFunction,
)

/// A live AES-256-GCM encryption (`decrypting == false`) or decryption.
export type =GcmStream = GcmStream(
  private library: DynamicLibrary,
  private functions: =GcmFunctions,
  private context: CipherContextPointer,
  private decrypting: Bool,
  private processed: Int,
)

export type =GcmStreamStep =
  | GcmStreamChunk(stream: =GcmStream, output: Bytes)
  | GcmStreamFailed(error: ProviderError)

// 2^36 - 32 bytes: (2^39 - 256) bits, NIST SP 800-38D section 5.2.1.1.
let gcmMaximumStreamBytes: Int = 68719476704
let gcmMaximumChunkBytes: Int = 67108864

function gcmOperation(decrypting: Bool, step: String): String {
  return if (decrypting) {
    produce "aes256GcmOpen" + step
  } else {
    produce "aes256GcmSeal" + step
  }
}

function loadGcmSymbols(
  library: DynamicLibrary,
  decrypting: Bool,
): Result<GcmSymbols, ProviderError> {
  let direction = if (decrypting) { produce "Decrypt" } else { produce "Encrypt" }
  let contextNew = try symbol(library: library, name: "EVP_CIPHER_CTX_new")
  let contextFree = try symbol(library: library, name: "EVP_CIPHER_CTX_free")
  let cipher = try symbol(library: library, name: "EVP_aes_256_gcm")
  let init = try symbol(library: library, name: "EVP_" + direction + "Init_ex")
  let update = try symbol(library: library, name: "EVP_" + direction + "Update")
  let final = try symbol(library: library, name: "EVP_" + direction + "Final_ex")
  let control = try symbol(library: library, name: "EVP_CIPHER_CTX_ctrl")
  return Ok(GcmSymbols(
    contextNew: contextNew,
    contextFree: contextFree,
    cipher: cipher,
    init: init,
    update: update,
    final: final,
    control: control,
  ))
}

/// Start an AES-256-GCM stream with a 32-byte key, a 12-byte nonce, and all
/// associated data (at most 64 MiB) supplied up front.
export function startGcmStream(
  decrypting: Bool,
  key: Bytes,
  nonce: Bytes,
  associatedData: Bytes,
): Result<=GcmStream, ProviderError> {
  let operation = gcmOperation(decrypting: decrypting, step: "Start")
  if (bytes.length(of: key) != 32 || bytes.length(of: nonce) != 12) {
    return Err(providerFailure(
      operation: operation,
      detail: "invalid AES-256-GCM key or nonce length",
    ))
  }
  if (bytes.length(of: associatedData) > gcmMaximumChunkBytes) {
    return Err(providerFailure(
      operation: operation,
      detail: "associatedData must fit within 64 MiB",
    ))
  }
  return match openLibrary(candidates: cryptoCandidates) {
    Err(error) => Err(providerFailure(operation: operation, detail: error.message)),
    Ok(library) => match loadGcmSymbols(library: library, decrypting: decrypting) {
      Err(error) => {
        closeProviderLibrary(
          library: library,
          message: "dlclose failed for a live OpenSSL provider after GCM stream symbol loading failed",
        )
        produce Err(providerFailure(operation: operation, detail: error.message))
      },
      Ok(symbols) => primeGcmStream(
        library: library,
        symbols: symbols,
        decrypting: decrypting,
        key: key,
        nonce: nonce,
        associatedData: associatedData,
        operation: operation,
      ),
    },
  }
}

function primeGcmStream(
  library: DynamicLibrary,
  symbols: GcmSymbols,
  decrypting: Bool,
  key: Bytes,
  nonce: Bytes,
  associatedData: Bytes,
  operation: String,
): Result<=GcmStream, ProviderError> {
  let =contextNew = cipherContextNewFunction(of: symbols.contextNew)
  let =cipher = aes256GcmFunction(of: symbols.cipher)
  let =init = cipherInitFunction(of: symbols.init)
  let =update = cipherUpdateFunction(of: symbols.update)
  let =control = cipherControlFunction(of: symbols.control)
  let context = callCipherContextNew(fn: *contextNew)
  endCipherContextNewFunction(fn: contextNew)
  let cipherPointer = callAes256Gcm(fn: *cipher)
  endAes256GcmFunction(fn: cipher)
  let algorithmStatus = if (context == nullCipherContext || cipherPointer == nullCipher) {
    produce CInt(value: 0)
  } else {
    produce callCipherAlgorithmInit(
      fn: *init,
      context: context,
      cipher: cipherPointer,
      engine: nullEngine,
      key: nullPointer,
      nonce: nullPointer,
    )
  }
  let ivStatus = if (algorithmStatus.value == 1) {
    produce callCipherControlNull(
      fn: *control,
      context: context,
      command: CInt(value: 9),
      argument: CInt(value: 12),
      pointer: nullPointer,
    )
  } else {
    produce CInt(value: 0)
  }
  let keyStatus = if (ivStatus.value == 1) {
    produce callCipherKeyInit(
      fn: *init,
      context: context,
      cipher: nullCipher,
      engine: nullEngine,
      key: *key,
      nonce: *nonce,
    )
  } else {
    produce CInt(value: 0)
  }
  endCipherInitFunction(fn: init)
  let associatedDataLength = bytes.length(of: associatedData)
  let =aadWritten = makeWritten()
  let aadStatus = if (keyStatus.value != 1) {
    produce CInt(value: 0)
  } else if (associatedDataLength == 0) {
    produce CInt(value: 1)
  } else {
    produce callCipherAadUpdate(
      fn: *update,
      context: context,
      output: nullPointer,
      written: *aadWritten,
      input: *associatedData,
      inputLength: CInt(value: associatedDataLength),
    )
  }
  let aadAccepted = writtenValue(of: *aadWritten).value
  endWritten(of: aadWritten)
  let =stream = GcmStream(
    library: library,
    functions: GcmFunctions(
      contextFree: cipherContextFreeFunction(of: symbols.contextFree),
      update: update,
      final: cipherFinalFunction(of: symbols.final),
      control: control,
    ),
    context: context,
    decrypting: decrypting,
    processed: 0,
  )
  if (aadStatus.value != 1 || (associatedDataLength != 0 && aadAccepted != associatedDataLength)) {
    releaseGcmStream(stream: stream)
    return Err(providerFailure(
      operation: operation,
      detail: "cannot initialize the OpenSSL AES-256-GCM context",
    ))
  }
  return Ok(stream)
}

function releaseGcmStream(stream: =GcmStream): void {
  let GcmStream(library, =functions, context, _, _) = stream
  let GcmFunctions(=contextFree, =update, =final, =control) = functions
  if (context != nullCipherContext) {
    callCipherContextFree(fn: *contextFree, context: context)
  }
  endCipherContextFreeFunction(fn: contextFree)
  endCipherUpdateFunction(fn: update)
  endCipherFinalFunction(fn: final)
  endCipherControlFunction(fn: control)
  closeProviderLibrary(
    library: library,
    message: "dlclose failed for a live AES-GCM stream OpenSSL provider",
  )
  return void
}

function failGcmStream(stream: =GcmStream, operation: String, detail: String): =GcmStreamStep {
  releaseGcmStream(stream: stream)
  return GcmStreamFailed(error: providerFailure(operation: operation, detail: detail))
}

/// Encrypt or decrypt one chunk of at most 64 MiB. GCM is a stream mode, so
/// the output has exactly the chunk's length. Failure frees the stream.
export function updateGcmStream(stream: =GcmStream, chunk: Bytes): =GcmStreamStep {
  let GcmStream(library, =functions, context, decrypting, processed) = stream
  let operation = gcmOperation(decrypting: decrypting, step: "Update")
  let length = bytes.length(of: chunk)
  let total = exactAdd(left: processed, right: length, message: "AES-GCM stream length overflow")
  let =current = GcmStream(
    library: library,
    functions: functions,
    context: context,
    decrypting: decrypting,
    processed: total,
  )
  if (length > gcmMaximumChunkBytes) {
    return failGcmStream(
      stream: current,
      operation: operation,
      detail: "chunk must fit within 64 MiB",
    )
  }
  if (total > gcmMaximumStreamBytes) {
    return failGcmStream(
      stream: current,
      operation: operation,
      detail: "stream exceeds the NIST SP 800-38D limit of 2^36 - 32 bytes per nonce",
    )
  }
  if (length == 0) {
    return GcmStreamChunk(stream: current, output: bytes.empty)
  }
  return match allocateBuffer(capacity: length) {
    Err(error) => failGcmStream(stream: current, operation: operation, detail: error.message),
    Ok(=output) => {
      let OwnedBuffer(=storage, =reservation, allocated) = output
      let GcmStream(sameLibrary, =sameFunctions, sameContext, _, _) = current
      let GcmFunctions(=contextFree, =update, =final, =control) = sameFunctions
      let =written = makeWritten()
      let status = callCipherDataUpdate(
        fn: *update,
        context: sameContext,
        output: *storage,
        written: *written,
        input: *chunk,
        inputLength: CInt(value: length),
      )
      let produced = writtenValue(of: *written).value
      endWritten(of: written)
      let =next = GcmStream(
        library: sameLibrary,
        functions: GcmFunctions(
          contextFree: contextFree,
          update: update,
          final: final,
          control: control,
        ),
        context: sameContext,
        decrypting: decrypting,
        processed: total,
      )
      if (status.value == 1 && produced == length) {
        produce GcmStreamChunk(
          stream: next,
          output: freezeBuffer(
            buffer: OwnedBuffer(storage: storage, reservation: reservation, allocated: allocated),
            initialized: length,
          ),
        )
      } else {
        fillBytes(destination: *storage, value: FillByte(value: 0), count: HostSize(value: allocated))
        releaseBytes(storage: storage)
        managedStorage.release(reservation: reservation)
        produce failGcmStream(
          stream: next,
          operation: operation,
          detail: if (decrypting) { produce "decryption failed" } else { produce "encryption failed" },
        )
      }
    },
  }
}

/// Complete an encryption stream and return its 16-byte authentication tag.
export function sealFinishGcmStream(stream: =GcmStream): Result<Bytes, ProviderError> {
  let operation = "aes256GcmSealFinish"
  let GcmStream(library, =functions, context, decrypting, processed) = stream
  let =current = GcmStream(
    library: library,
    functions: functions,
    context: context,
    decrypting: decrypting,
    processed: processed,
  )
  if (decrypting) {
    releaseGcmStream(stream: current)
    return Err(providerFailure(operation: operation, detail: "stream is decrypting"))
  }
  return match allocateBuffer(capacity: 16) {
    Err(error) => {
      releaseGcmStream(stream: current)
      produce Err(providerFailure(operation: operation, detail: error.message))
    },
    Ok(=tag) => {
      let OwnedBuffer(=storage, =reservation, allocated) = tag
      let GcmStream(sameLibrary, =sameFunctions, sameContext, _, _) = current
      let GcmFunctions(=contextFree, =update, =final, =control) = sameFunctions
      let =written = makeWritten()
      let finalStatus = callCipherFinal(
        fn: *final,
        context: sameContext,
        output: *storage,
        written: *written,
      )
      let finalLength = writtenValue(of: *written).value
      endWritten(of: written)
      let tagStatus = if (finalStatus.value == 1 && finalLength == 0) {
        produce callCipherControlStorage(
          fn: *control,
          context: sameContext,
          command: CInt(value: 16),
          argument: CInt(value: 16),
          pointer: *storage,
        )
      } else {
        produce CInt(value: 0)
      }
      releaseGcmStream(stream: GcmStream(
        library: sameLibrary,
        functions: GcmFunctions(
          contextFree: contextFree,
          update: update,
          final: final,
          control: control,
        ),
        context: sameContext,
        decrypting: decrypting,
        processed: processed,
      ))
      if (tagStatus.value == 1) {
        produce Ok(freezeBuffer(
          buffer: OwnedBuffer(storage: storage, reservation: reservation, allocated: allocated),
          initialized: 16,
        ))
      } else {
        fillBytes(destination: *storage, value: FillByte(value: 0), count: HostSize(value: allocated))
        releaseBytes(storage: storage)
        managedStorage.release(reservation: reservation)
        produce Err(providerFailure(operation: operation, detail: "encryption failed"))
      }
    },
  }
}

/// Verify the exact 16-byte tag and complete a decryption stream. Returns the
/// final plaintext, which is always empty for GCM.
export function openFinishGcmStream(
  stream: =GcmStream,
  tag: Bytes,
): Result<Bytes, ProviderError> {
  let operation = "aes256GcmOpenFinish"
  let GcmStream(library, =functions, context, decrypting, processed) = stream
  let =current = GcmStream(
    library: library,
    functions: functions,
    context: context,
    decrypting: decrypting,
    processed: processed,
  )
  if (!decrypting) {
    releaseGcmStream(stream: current)
    return Err(providerFailure(operation: operation, detail: "stream is encrypting"))
  }
  if (bytes.length(of: tag) != 16) {
    releaseGcmStream(stream: current)
    return Err(providerFailure(
      operation: operation,
      detail: "authentication tag must be exactly 16 bytes",
    ))
  }
  return match allocateBuffer(capacity: 16) {
    Err(error) => {
      releaseGcmStream(stream: current)
      produce Err(providerFailure(operation: operation, detail: error.message))
    },
    Ok(=expected) => {
      let OwnedBuffer(=storage, =reservation, allocated) = expected
      let GcmStream(sameLibrary, =sameFunctions, sameContext, _, _) = current
      let GcmFunctions(=contextFree, =update, =final, =control) = sameFunctions
      copyBytes(destination: *storage, source: *tag, count: HostSize(value: 16))
      let tagStatus = callCipherControlStorage(
        fn: *control,
        context: sameContext,
        command: CInt(value: 17),
        argument: CInt(value: 16),
        pointer: *storage,
      )
      let =written = makeWritten()
      let finalStatus = if (tagStatus.value == 1) {
        produce callCipherFinal(
          fn: *final,
          context: sameContext,
          output: *storage,
          written: *written,
        )
      } else {
        produce CInt(value: 0)
      }
      let finalLength = writtenValue(of: *written).value
      endWritten(of: written)
      releaseGcmStream(stream: GcmStream(
        library: sameLibrary,
        functions: GcmFunctions(
          contextFree: contextFree,
          update: update,
          final: final,
          control: control,
        ),
        context: sameContext,
        decrypting: decrypting,
        processed: processed,
      ))
      releaseBuffer(buffer: OwnedBuffer(storage: storage, reservation: reservation, allocated: allocated))
      if (finalStatus.value == 1 && finalLength == 0) {
        produce Ok(bytes.empty)
      } else {
        produce Err(providerFailure(operation: operation, detail: "authentication failed"))
      }
    },
  }
}

export function abortGcmStream(stream: =GcmStream): void {
  releaseGcmStream(stream: stream)
  return void
}
