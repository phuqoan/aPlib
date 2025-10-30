# aPLib API Reference

This document provides a reference for the public functions in the aPLib library.

## Function Categories

The aPLib library provides two sets of functions:

*   **`aP_*` functions:** These are the original, unsafe functions. They do not perform any bounds checking and can be faster, but they are also more dangerous. Use these only if you are sure that your input data is valid and your buffers are large enough.
*   **`aPsafe_*` functions:** These are the safe versions of the functions. They perform bounds checking and are generally recommended for use.

## Compression Functions

### `aP_pack`

```c
unsigned int __cdecl aP_pack(const void *source,
                             void *destination,
                             unsigned int length,
                             void *workmem,
                             int (__cdecl *callback)(unsigned int, unsigned int, unsigned int, void *),
                             void *cbparam);
```

Compresses a block of data.

*   **`source`:** A pointer to the data to be compressed.
*   **`destination`:** A pointer to the buffer where the compressed data will be stored.
*   **`length`:** The length of the source data in bytes.
*   **`workmem`:** A pointer to a work memory buffer. The size of this buffer must be at least `aP_workmem_size(length)`.
*   **`callback`:** An optional callback function for progress reporting.
*   **`cbparam`:** An optional parameter to be passed to the callback function.

**Returns:** The size of the compressed data in bytes, or `APLIB_ERROR` if an error occurred.

### `aPsafe_pack`

```c
unsigned int __cdecl aPsafe_pack(const void *source,
                                 void *destination,
                                 unsigned int length,
                                 void *workmem,
                                 int (__cdecl *callback)(unsigned int, unsigned int, unsigned int, void *),
                                 void *cbparam);
```

The safe version of `aP_pack`. It performs the same function but with additional safety checks.

## Decompression Functions

### `aP_depack_asm`

```c
unsigned int __cdecl aP_depack_asm(const void *source, void *destination);
```

Decompresses a block of data.

*   **`source`:** A pointer to the compressed data.
*   **`destination`:** A pointer to the buffer where the decompressed data will be stored.

**Returns:** The size of the decompressed data in bytes.

### `aP_depack_asm_fast`

```c
unsigned int __cdecl aP_depack_asm_fast(const void *source, void *destination);
```

A faster version of `aP_depack_asm`. It may be less safe.

### `aP_depack_asm_safe`

```c
unsigned int __cdecl aP_depack_asm_safe(const void *source,
                                        unsigned int srclen,
                                        void *destination,
                                        unsigned int dstlen);
```

The safe version of `aP_depack_asm`. It takes the lengths of the source and destination buffers as parameters to prevent buffer overflows.

### `aPsafe_depack`

```c
unsigned int __cdecl aPsafe_depack(const void *source,
                                   unsigned int srclen,
                                   void *destination,
                                   unsigned int dstlen);
```

The safe version of `aP_depack_asm`. It performs the same function but with additional safety checks.

## Utility Functions

### `aP_workmem_size`

```c
unsigned int __cdecl aP_workmem_size(unsigned int inputsize);
```

Calculates the required size of the work memory buffer for compression.

*   **`inputsize`:** The size of the data to be compressed.

**Returns:** The required size of the work memory buffer in bytes.

### `aP_max_packed_size`

```c
unsigned int __cdecl aP_max_packed_size(unsigned int inputsize);
```

Calculates the maximum possible size of the compressed data.

*   **`inputsize`:** The size of the data to be compressed.

**Returns:** The maximum possible size of the compressed data in bytes.

### `aP_crc32`

```c
unsigned int __cdecl aP_crc32(const void *source, unsigned int length);
```

Calculates the CRC32 checksum of a block of data.

*   **`source`:** A pointer to the data.
*   **`length`:** The length of the data in bytes.

**Returns:** The CRC32 checksum.

### `aPsafe_check`

```c
unsigned int __cdecl aPsafe_check(const void *source);
```

Checks the integrity of a compressed data block.

*   **`source`:** A pointer to the compressed data.

**Returns:** `1` if the data is valid, `0` otherwise.

### `aPsafe_get_orig_size`

```c
unsigned int __cdecl aPsafe_get_orig_size(const void *source);
```

Gets the original size of the data from a compressed block.

*   **`source`:** A pointer to the compressed data.

**Returns:** The original size of the data in bytes, or `APLIB_ERROR` if the data is invalid.
