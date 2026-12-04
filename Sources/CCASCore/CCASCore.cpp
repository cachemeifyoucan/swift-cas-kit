//===--- CCASCore.cpp - C interface to the vendored LLVM CAS ----*- C++ -*-===//
//
// Part of CASKit.
//
//===----------------------------------------------------------------------===//

#include "CCASCore.h"

#include "llvm/ADT/DenseMap.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/ADT/StringRef.h"
#include "llvm/CAS/ActionCache.h"
#include "llvm/CAS/BuiltinCASContext.h"
#include "llvm/CAS/BuiltinObjectHasher.h"
#include "llvm/CAS/BuiltinUnifiedCASDatabases.h"
#include "llvm/CAS/ObjectStore.h"
#include "llvm/Support/BLAKE3.h"
#include "llvm/Support/Error.h"

#include <cstdlib>
#include <cstring>
#include <memory>
#include <string>
#include <type_traits>
#include <utility>
#include <vector>

using namespace llvm;
using namespace llvm::cas;

struct cascore_store_s {
  std::shared_ptr<ObjectStore> CAS;
  std::shared_ptr<ActionCache> AC;
};

namespace {

static_assert(sizeof(builtin::HashType) == CASCORE_BUILTIN_DIGEST_SIZE,
              "CASCORE_BUILTIN_DIGEST_SIZE must match the builtin CAS hash");

// A loaded object is an ObjectProxy kept by value in the opaque C struct.
static_assert(std::is_trivially_copyable_v<ObjectProxy>,
              "ObjectProxy must be trivially copyable to live in a C struct");
static_assert(sizeof(ObjectProxy) <= sizeof(cascore_object_t),
              "cascore_object_t is too small for ObjectProxy");
static_assert(alignof(ObjectProxy) <= alignof(cascore_object_t),
              "cascore_object_t is under-aligned for ObjectProxy");

char *copyString(StringRef S) {
  char *Result = static_cast<char *>(std::malloc(S.size() + 1));
  std::memcpy(Result, S.data(), S.size());
  Result[S.size()] = '\0';
  return Result;
}

/// Consumes \p E; reports it through \p Out if the caller asked for it.
/// \returns true, so callers can `return reportError(...)`.
bool reportError(Error E, char **Out) {
  std::string Message = toString(std::move(E));
  if (Out)
    *Out = copyString(Message);
  return true;
}

bool reportError(const Twine &Message, char **Out) {
  return reportError(createStringError(inconvertibleErrorCode(), Message), Out);
}

cascore_ref_t wrap(const ObjectStore &CAS, ObjectRef Ref) {
  return cascore_ref_t{Ref.getInternalRef(CAS)};
}

ObjectRef unwrap(const ObjectStore &CAS, cascore_ref_t Ref) {
  return ObjectRef::getFromInternalRef(CAS, Ref.opaque);
}

cascore_object_t wrap(const ObjectProxy &Proxy) {
  cascore_object_t Object{};
  std::memcpy(&Object, &Proxy, sizeof(ObjectProxy));
  return Object;
}

const ObjectProxy &unwrap(const cascore_object_t &Object) {
  return *reinterpret_cast<const ObjectProxy *>(&Object);
}

/// Copies \p Hash into \p Out. \returns false if it doesn't fit.
[[nodiscard]] bool toDigest(ArrayRef<uint8_t> Hash, cascore_digest_t &Out) {
  if (Hash.size() > CASCORE_MAX_DIGEST_SIZE)
    return false;
  std::memset(&Out, 0, sizeof(Out));
  std::memcpy(Out.bytes, Hash.data(), Hash.size());
  Out.size = Hash.size();
  return true;
}

bool reportOversizedDigest(size_t Size, char **Out) {
  return reportError("digest of " + Twine(Size) + " bytes exceeds the " +
                         Twine(CASCORE_MAX_DIGEST_SIZE) + "-byte limit",
                     Out);
}

cascore_digest_t toBuiltinDigest(const builtin::HashType &Hash) {
  cascore_digest_t Digest;
  bool Fits = toDigest(Hash, Digest);
  assert(Fits && "builtin digests always fit");
  (void)Fits;
  return Digest;
}

ArrayRef<uint8_t> toArrayRef(const cascore_digest_t &Digest) {
  assert(Digest.size <= CASCORE_MAX_DIGEST_SIZE && "corrupt digest");
  return ArrayRef(Digest.bytes, Digest.size);
}

CASID toCASID(const ObjectStore &CAS, const cascore_digest_t &Digest) {
  return CASID::create(&CAS.getContext(), toStringRef(toArrayRef(Digest)));
}

ArrayRef<char> toArrayRef(cascore_data_t Data) {
  if (Data.size == 0)
    return {};
  return ArrayRef(static_cast<const char *>(Data.data), Data.size);
}

bool isBuiltin(const ObjectStore &CAS) {
  return CAS.getContext().getHashSchemaIdentifier() ==
         builtin::BuiltinCASContext::getDefaultContext()
             .getHashSchemaIdentifier();
}

builtin::HashType hashBuiltinObject(cascore_data_t Data,
                                    const cascore_digest_t *RefDigests,
                                    size_t NumRefs) {
  SmallVector<ArrayRef<uint8_t>, 16> Refs;
  Refs.reserve(NumRefs);
  for (size_t I = 0; I != NumRefs; ++I)
    Refs.push_back(toArrayRef(RefDigests[I]));
  return BuiltinObjectHasher<builtin::HasherT>::hashObject(Refs,
                                                           toArrayRef(Data));
}

} // namespace

void cascore_string_dispose(char *String) { std::free(String); }

//===--- Stores -----------------------------------------------------------===//

cascore_store_t cascore_store_create_in_memory(void) {
  return new cascore_store_s{createInMemoryCAS(), createInMemoryActionCache()};
}

cascore_store_t cascore_store_create_on_disk(const char *Path,
                                             char **OutError) {
  auto DBs = createOnDiskUnifiedCASDatabases(Path);
  if (!DBs) {
    reportError(DBs.takeError(), OutError);
    return nullptr;
  }
  return new cascore_store_s{std::move(DBs->first), std::move(DBs->second)};
}

cascore_store_t cascore_store_create_plugin(const char *PluginPath,
                                            const char *OnDiskPath,
                                            const char *const *OptionNames,
                                            const char *const *OptionValues,
                                            size_t NumOptions,
                                            char **OutError) {
  std::vector<std::pair<std::string, std::string>> Options;
  Options.reserve(NumOptions);
  for (size_t I = 0; I != NumOptions; ++I)
    Options.emplace_back(OptionNames[I], OptionValues[I]);

  auto DBs = createPluginCASDatabases(PluginPath, OnDiskPath, Options);
  if (!DBs) {
    reportError(DBs.takeError(), OutError);
    return nullptr;
  }
  return new cascore_store_s{std::move(DBs->first), std::move(DBs->second)};
}

void cascore_store_dispose(cascore_store_t Store) { delete Store; }

char *cascore_store_get_hash_schema(cascore_store_t Store) {
  return copyString(Store->CAS->getContext().getHashSchemaIdentifier());
}

bool cascore_store_get_storage_size(cascore_store_t Store, uint64_t *OutSize,
                                    bool *OutFound, char **OutError) {
  Expected<std::optional<uint64_t>> Size = Store->CAS->getStorageSize();
  if (!Size)
    return reportError(Size.takeError(), OutError);
  *OutFound = Size->has_value();
  *OutSize = Size->value_or(0);
  return false;
}

//===--- Objects ----------------------------------------------------------===//

bool cascore_store_put(cascore_store_t Store, cascore_data_t Data,
                       const cascore_ref_t *Refs, size_t NumRefs,
                       cascore_ref_t *OutRef, char **OutError) {
  ObjectStore &CAS = *Store->CAS;
  SmallVector<ObjectRef, 16> RefList;
  RefList.reserve(NumRefs);
  for (size_t I = 0; I != NumRefs; ++I)
    RefList.push_back(unwrap(CAS, Refs[I]));

  Expected<ObjectRef> Ref = CAS.store(RefList, toArrayRef(Data));
  if (!Ref)
    return reportError(Ref.takeError(), OutError);
  *OutRef = wrap(CAS, *Ref);
  return false;
}

bool cascore_store_put_object(cascore_store_t Store, cascore_data_t Data,
                              const cascore_ref_t *Refs, size_t NumRefs,
                              cascore_object_t *OutObject, char **OutError) {
  ObjectStore &CAS = *Store->CAS;
  SmallVector<ObjectRef, 16> RefList;
  RefList.reserve(NumRefs);
  for (size_t I = 0; I != NumRefs; ++I)
    RefList.push_back(unwrap(CAS, Refs[I]));

  Expected<ObjectProxy> Proxy =
      CAS.createProxy(RefList, toStringRef(toArrayRef(Data)));
  if (!Proxy)
    return reportError(Proxy.takeError(), OutError);
  *OutObject = wrap(*Proxy);
  return false;
}

cascore_lookup_result_t cascore_store_load(cascore_store_t Store,
                                           cascore_ref_t Ref,
                                           cascore_object_t *OutObject,
                                           char **OutError) {
  ObjectStore &CAS = *Store->CAS;
  Expected<std::optional<ObjectProxy>> Proxy =
      CAS.getProxyIfExists(unwrap(CAS, Ref));
  if (!Proxy) {
    reportError(Proxy.takeError(), OutError);
    return CASCORE_LOOKUP_ERROR;
  }
  if (!*Proxy)
    return CASCORE_LOOKUP_NOT_FOUND;
  *OutObject = wrap(**Proxy);
  return CASCORE_LOOKUP_FOUND;
}

cascore_ref_t cascore_object_get_ref(cascore_object_t Object) {
  const ObjectProxy &Proxy = unwrap(Object);
  return wrap(Proxy.getCAS(), Proxy.getRef());
}

cascore_data_t cascore_object_get_data(cascore_object_t Object) {
  StringRef Data = unwrap(Object).getData();
  return cascore_data_t{Data.data(), Data.size()};
}

size_t cascore_object_get_num_refs(cascore_object_t Object) {
  return unwrap(Object).getNumReferences();
}

cascore_ref_t cascore_object_get_ref_at(cascore_object_t Object, size_t Index) {
  const ObjectProxy &Proxy = unwrap(Object);
  return wrap(Proxy.getCAS(), Proxy.getReference(Index));
}

bool cascore_store_get_digest(cascore_store_t Store, cascore_ref_t Ref,
                              cascore_digest_t *OutDigest, char **OutError) {
  ObjectStore &CAS = *Store->CAS;
  CASID ID = CAS.getID(unwrap(CAS, Ref));
  if (!toDigest(ID.getHash(), *OutDigest))
    return reportOversizedDigest(ID.getHash().size(), OutError);
  return false;
}

bool cascore_store_get_ref(cascore_store_t Store, cascore_digest_t Digest,
                           cascore_ref_t *OutRef) {
  ObjectStore &CAS = *Store->CAS;
  std::optional<ObjectRef> Ref = CAS.getReference(toCASID(CAS, Digest));
  if (!Ref)
    return false;
  *OutRef = wrap(CAS, *Ref);
  return true;
}

namespace {

/// Imports `Root` and what it references from `From` into `To`, which use the
/// same hash schema. An object `To` already has is taken as is, with
/// everything it references: an object is only ever stored after its refs.
Expected<ObjectRef> importSameSchema(ObjectStore &To, ObjectStore &From,
                                     ObjectRef Root) {
  DenseMap<ObjectRef, ObjectRef> Imported; // From ref -> To ref.
  auto Existing = [&](ObjectRef Ref) -> Expected<std::optional<ObjectRef>> {
    auto Found = Imported.find(Ref);
    if (Found != Imported.end())
      return Found->second;
    std::optional<ObjectRef> Candidate = To.getReference(From.getID(Ref));
    if (!Candidate)
      return std::nullopt;
    Expected<bool> Materialized = To.isMaterialized(*Candidate);
    if (!Materialized)
      return Materialized.takeError();
    if (!*Materialized)
      return std::nullopt;
    Imported.try_emplace(Ref, *Candidate);
    return *Candidate;
  };

  if (Expected<std::optional<ObjectRef>> Found = Existing(Root); !Found)
    return Found.takeError();
  else if (*Found)
    return **Found;

  struct Frame {
    ObjectRef Ref;
    ObjectProxy Proxy;
    size_t Next = 0;
    SmallVector<ObjectRef, 8> Refs;
  };
  SmallVector<Frame, 16> Stack;
  Expected<ObjectProxy> RootProxy = From.getProxy(Root);
  if (!RootProxy)
    return RootProxy.takeError();
  Stack.push_back(Frame{Root, *RootProxy});

  while (true) {
    Frame &Top = Stack.back();
    if (Top.Next < Top.Proxy.getNumReferences()) {
      ObjectRef Child = Top.Proxy.getReference(Top.Next++);
      Expected<std::optional<ObjectRef>> Found = Existing(Child);
      if (!Found)
        return Found.takeError();
      if (*Found) {
        Top.Refs.push_back(**Found);
        continue;
      }
      Expected<ObjectProxy> ChildProxy = From.getProxy(Child);
      if (!ChildProxy)
        return ChildProxy.takeError();
      Stack.push_back(Frame{Child, *ChildProxy}); // Invalidates `Top`.
      continue;
    }
    StringRef Data = Top.Proxy.getData();
    Expected<ObjectRef> Stored =
        To.store(Top.Refs, ArrayRef<char>(Data.data(), Data.size()));
    if (!Stored)
      return Stored.takeError();
    Imported.try_emplace(Top.Ref, *Stored);
    Stack.pop_back();
    if (Stack.empty())
      return *Stored;
    Stack.back().Refs.push_back(*Stored);
  }
}

} // namespace

bool cascore_store_import(cascore_store_t Destination, cascore_store_t Source,
                          cascore_ref_t SourceRef, cascore_ref_t *OutRef,
                          char **OutError) {
  ObjectStore &To = *Destination->CAS;
  ObjectStore &From = *Source->CAS;
  ObjectRef Root = unwrap(From, SourceRef);
  Expected<ObjectRef> Ref = To.getContext().getHashSchemaIdentifier() ==
                                    From.getContext().getHashSchemaIdentifier()
                                ? importSameSchema(To, From, Root)
                                : To.importObject(From, Root);
  if (!Ref)
    return reportError(Ref.takeError(), OutError);
  *OutRef = wrap(To, *Ref);
  return false;
}

char *cascore_store_print_digest(cascore_store_t Store, cascore_digest_t Digest,
                                 char **OutError) {
  (void)OutError; // Printing cannot fail today; the parameter is reserved.
  return copyString(toCASID(*Store->CAS, Digest).toString());
}

bool cascore_store_parse_digest(cascore_store_t Store, const char *Printed,
                                cascore_digest_t *OutDigest, char **OutError) {
  Expected<CASID> ID = Store->CAS->parseID(Printed);
  if (!ID)
    return reportError(ID.takeError(), OutError);
  if (!toDigest(ID->getHash(), *OutDigest))
    return reportOversizedDigest(ID->getHash().size(), OutError);
  return false;
}

//===--- Hashing ----------------------------------------------------------===//

bool cascore_store_hash_object(cascore_store_t Store, cascore_data_t Data,
                               const cascore_digest_t *RefDigests,
                               size_t NumRefs, cascore_digest_t *OutDigest,
                               char **OutError) {
  const ObjectStore &CAS = *Store->CAS;
  if (!isBuiltin(CAS))
    return reportError("hash schema '" +
                           CAS.getContext().getHashSchemaIdentifier() +
                           "' cannot hash an object without storing it",
                       OutError);
  for (size_t I = 0; I != NumRefs; ++I)
    if (RefDigests[I].size != CASCORE_BUILTIN_DIGEST_SIZE)
      return reportError("ref digest " + Twine(I) + " is not a builtin digest",
                         OutError);
  *OutDigest = toBuiltinDigest(hashBuiltinObject(Data, RefDigests, NumRefs));
  return false;
}

cascore_digest_t cascore_builtin_hash_object(cascore_data_t Data,
                                             const cascore_digest_t *RefDigests,
                                             size_t NumRefs) {
  return toBuiltinDigest(hashBuiltinObject(Data, RefDigests, NumRefs));
}

cascore_digest_t cascore_blake3(cascore_data_t Data) {
  ArrayRef<char> Bytes = toArrayRef(Data);
  return toBuiltinDigest(BLAKE3::hash(
      ArrayRef(reinterpret_cast<const uint8_t *>(Bytes.data()), Bytes.size())));
}

//===--- Action cache -----------------------------------------------------===//

cascore_lookup_result_t cascore_actioncache_get(cascore_store_t Store,
                                                cascore_digest_t Key,
                                                cascore_digest_t *OutValue,
                                                char **OutError) {
  Expected<std::optional<CASID>> Value =
      Store->AC->get(toCASID(*Store->CAS, Key));
  if (!Value) {
    reportError(Value.takeError(), OutError);
    return CASCORE_LOOKUP_ERROR;
  }
  if (!*Value)
    return CASCORE_LOOKUP_NOT_FOUND;
  if (!toDigest((*Value)->getHash(), *OutValue)) {
    reportOversizedDigest((*Value)->getHash().size(), OutError);
    return CASCORE_LOOKUP_ERROR;
  }
  return CASCORE_LOOKUP_FOUND;
}

bool cascore_actioncache_put(cascore_store_t Store, cascore_digest_t Key,
                             cascore_digest_t Value, char **OutError) {
  const ObjectStore &CAS = *Store->CAS;
  if (Error E = Store->AC->put(toCASID(CAS, Key), toCASID(CAS, Value)))
    return reportError(std::move(E), OutError);
  return false;
}
