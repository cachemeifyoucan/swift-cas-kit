//===--- CCASCore.h - C interface to the vendored LLVM CAS ------*- C -*-===//
//
// Part of CASKit.
//
//===----------------------------------------------------------------------===//
//
// A small C layer over llvm::cas::ObjectStore and llvm::cas::ActionCache from
// the vendored LLVM CAS. A store is one of:
//
// - the builtin in-memory CAS,
// - the builtin on-disk CAS,
// - a CAS plugin: a dynamic library implementing the LLVM CAS plugin C API
//   (llvm-c/CAS/PluginAPI_functions.h), which can use any hash function.
//
// Digests are only comparable between stores with the same hash schema (see
// `cascore_store_get_hash_schema`). Both builtin stores use the schema
// `CASCORE_BUILTIN_HASH_SCHEMA` (BLAKE3, 32-byte digests).
//
// Conventions:
// - Functions that can fail return `true` on error, and set `*error` (if
//   non-NULL) to a message that must be released with
//   `cascore_string_dispose`.
// - `cascore_ref_t` and `cascore_object_t` values are only valid with the
//   store that produced them, and only while that store is alive.
//
//===----------------------------------------------------------------------===//

#ifndef CCASCORE_H
#define CCASCORE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
#define CASCORE_BEGIN_DECLS extern "C" {
#define CASCORE_END_DECLS }
#else
#define CASCORE_BEGIN_DECLS
#define CASCORE_END_DECLS
#endif

CASCORE_BEGIN_DECLS

#pragma clang assume_nonnull begin

/// The largest digest any store may use, in bytes.
#define CASCORE_MAX_DIGEST_SIZE 128

/// The size of a builtin (BLAKE3) digest, in bytes.
#define CASCORE_BUILTIN_DIGEST_SIZE 32

/// The hash schema of the builtin stores.
#define CASCORE_BUILTIN_HASH_SCHEMA "llvm.cas.builtin.v2[BLAKE3]"

/// An object store paired with its action cache.
typedef struct cascore_store_s *cascore_store_t;

/// Reference to an object in a specific store.
typedef struct {
  uint64_t opaque;
} cascore_ref_t;

/// A loaded object. Its data stays valid, at a stable address, for as long
/// as the store that loaded it.
typedef struct {
  uint64_t opaque[4];
} cascore_object_t;

/// The digest identifying an object within a hash schema.
typedef struct {
  uint8_t bytes[CASCORE_MAX_DIGEST_SIZE];
  size_t size;
} cascore_digest_t;

/// A borrowed buffer.
typedef struct {
  const void *_Nullable data;
  size_t size;
} cascore_data_t;

typedef enum {
  CASCORE_LOOKUP_FOUND = 0,
  CASCORE_LOOKUP_NOT_FOUND = 1,
  CASCORE_LOOKUP_ERROR = 2,
} cascore_lookup_result_t;

/// Releases a string returned by another function.
void cascore_string_dispose(char *string);

//===--- Stores -----------------------------------------------------------===//

/// Creates a builtin store whose objects live in memory until it is disposed.
cascore_store_t cascore_store_create_in_memory(void);

/// Creates or opens a builtin persistent store in the directory at `path`.
/// \returns NULL on error.
cascore_store_t _Nullable cascore_store_create_on_disk(
    const char *path, char *_Nullable *_Nullable error);

/// Loads the CAS plugin at `plugin_path` and creates a store with it.
///
/// \param ondisk_path the directory the plugin keeps its data in.
/// \param option_names, option_values `num_options` plugin-specific options.
/// \returns NULL on error.
cascore_store_t _Nullable cascore_store_create_plugin(
    const char *plugin_path, const char *ondisk_path,
    const char *const _Nonnull *_Nullable option_names,
    const char *const _Nonnull *_Nullable option_values, size_t num_options,
    char *_Nullable *_Nullable error);

/// Releases the store. Every ref and object from it becomes invalid.
void cascore_store_dispose(cascore_store_t store);

/// \returns the identifier of the store's hash schema. Release it with
/// `cascore_string_dispose`.
char *cascore_store_get_hash_schema(cascore_store_t store);

/// Gets the size of the store's persistent data, in bytes.
/// \returns true on error. `*out_found` is false for stores that don't
/// report a size, such as the in-memory store.
bool cascore_store_get_storage_size(cascore_store_t store, uint64_t *out_size,
                                    bool *out_found,
                                    char *_Nullable *_Nullable error);

//===--- Objects ----------------------------------------------------------===//

/// Stores an object made of `data` and `refs`, or finds the existing one with
/// the same content.
/// \returns true on error.
bool cascore_store_put(cascore_store_t store, cascore_data_t data,
                       const cascore_ref_t *_Nullable refs, size_t num_refs,
                       cascore_ref_t *out_ref,
                       char *_Nullable *_Nullable error);

/// Like `cascore_store_put`, but returns the stored object loaded.
/// \returns true on error.
bool cascore_store_put_object(cascore_store_t store, cascore_data_t data,
                              const cascore_ref_t *_Nullable refs,
                              size_t num_refs, cascore_object_t *out_object,
                              char *_Nullable *_Nullable error);

/// Loads the object `ref` points to.
cascore_lookup_result_t cascore_store_load(cascore_store_t store,
                                           cascore_ref_t ref,
                                           cascore_object_t *out_object,
                                           char *_Nullable *_Nullable error);

/// \returns the ref of a loaded object.
cascore_ref_t cascore_object_get_ref(cascore_object_t object);

/// \returns the data of a loaded object. Valid while the store is alive.
cascore_data_t cascore_object_get_data(cascore_object_t object);

/// \returns the number of refs in a loaded object.
size_t cascore_object_get_num_refs(cascore_object_t object);

/// \returns the ref at `index` in a loaded object.
cascore_ref_t cascore_object_get_ref_at(cascore_object_t object, size_t index);

/// Gets the digest of the object `ref` points to.
/// \returns true on error (the digest is larger than
/// `CASCORE_MAX_DIGEST_SIZE`).
bool cascore_store_get_digest(cascore_store_t store, cascore_ref_t ref,
                              cascore_digest_t *out_digest,
                              char *_Nullable *_Nullable error);

/// Finds the ref for `digest` if the store knows about it. A ref may be
/// returned for an object whose content is not present (yet); loading it
/// then reports `CASCORE_LOOKUP_NOT_FOUND`.
/// \returns true if a ref was found.
bool cascore_store_get_ref(cascore_store_t store, cascore_digest_t digest,
                           cascore_ref_t *out_ref);

/// Copies the object `source_ref` from `source`, and everything reachable
/// from it, into `destination`.
///
/// If both stores use the same hash schema, objects `destination` already has
/// are skipped along with everything they reference, so the cost is
/// proportional to what is missing. Otherwise every object is re-hashed with
/// the destination's schema.
/// \returns true on error.
bool cascore_store_import(cascore_store_t destination, cascore_store_t source,
                          cascore_ref_t source_ref, cascore_ref_t *out_ref,
                          char *_Nullable *_Nullable error);

/// Prints `digest` in the store's format. Release the result with
/// `cascore_string_dispose`.
/// \returns NULL on error.
char *_Nullable cascore_store_print_digest(cascore_store_t store,
                                           cascore_digest_t digest,
                                           char *_Nullable *_Nullable error);

/// Parses a digest printed by `cascore_store_print_digest`.
/// \returns true on error.
bool cascore_store_parse_digest(cascore_store_t store, const char *printed,
                                cascore_digest_t *out_digest,
                                char *_Nullable *_Nullable error);

//===--- Hashing ----------------------------------------------------------===//

/// Computes the digest an object made of `data` and refs with `ref_digests`
/// would have in `store`, without storing it.
///
/// Only builtin stores support this: the plugin API has no way to hash
/// without storing.
/// \returns true on error.
bool cascore_store_hash_object(cascore_store_t store, cascore_data_t data,
                               const cascore_digest_t *_Nullable ref_digests,
                               size_t num_refs, cascore_digest_t *out_digest,
                               char *_Nullable *_Nullable error);

/// \returns the digest an object made of `data` and refs with `ref_digests`
/// has in the builtin schema. Every `ref_digests` entry must be a builtin
/// digest (`CASCORE_BUILTIN_DIGEST_SIZE` bytes).
cascore_digest_t
cascore_builtin_hash_object(cascore_data_t data,
                            const cascore_digest_t *_Nullable ref_digests,
                            size_t num_refs);

/// \returns the plain BLAKE3 hash of `data`.
cascore_digest_t cascore_blake3(cascore_data_t data);

//===--- Action cache -----------------------------------------------------===//

/// Looks up the value cached for `key`. Keys and values are digests in the
/// store's hash schema.
cascore_lookup_result_t
cascore_actioncache_get(cascore_store_t store, cascore_digest_t key,
                        cascore_digest_t *out_value,
                        char *_Nullable *_Nullable error);

/// Caches `value` for `key`. A key can only ever map to one value: putting a
/// different value for an existing key is an error.
/// \returns true on error.
bool cascore_actioncache_put(cascore_store_t store, cascore_digest_t key,
                             cascore_digest_t value,
                             char *_Nullable *_Nullable error);

#pragma clang assume_nonnull end

CASCORE_END_DECLS

#endif // CCASCORE_H
