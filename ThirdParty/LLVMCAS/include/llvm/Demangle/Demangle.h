// This is a stand-in instead of the real 'Demangle.h' to avoid needing to
// bring in the Demangle library.

#ifndef LLVM_DEMANGLE_DEMANGLE_H
#define LLVM_DEMANGLE_DEMANGLE_H

#include "llvm/Config/caskit-prefix.h"

namespace llvm {
inline char *itaniumDemangle(std::string_view mangled_name, bool ParseParams = true) {
  return nullptr;
}
}

#endif
