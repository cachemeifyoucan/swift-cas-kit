/*===------- llvm/Config/caskit-prefix.h --------------------------*- C -*-===*/
/*                                                                            */
/* Part of the LLVM Project, under the Apache License v2.0 with LLVM          */
/* Exceptions.                                                                */
/* See https://llvm.org/LICENSE.txt for license information.                  */
/* SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception                    */
/*                                                                            */
/*===----------------------------------------------------------------------===*/

#ifndef CASKIT_LLVM_PREFIX_H
#define CASKIT_LLVM_PREFIX_H

/* Rename all of the llvm symbols so that they will not collide if another copy
 * of llvm is linked into the same image (for example when CASKit is used from
 * a compiler plugin loaded into swift-frontend). A source-level rename works
 * around the lack of symbol visibility controls in SwiftPM.
 *
 * The C symbols of the vendored BLAKE3 (`llvm_blake3_*`) are renamed to
 * `caskit_blake3_*` textually by the import-llvm plugin instead.
 */

#define llvm caskit_llvm
#define LLVMEnablePrettyStackTrace caskit_LLVMEnablePrettyStackTrace
#define LLVMParseCommandLineOptions caskit_LLVMParseCommandLineOptions
#define LLVMResetFatalErrorHandler caskit_LLVMResetFatalErrorHandler
#define LLVMInstallFatalErrorHandler caskit_LLVMInstallFatalErrorHandler

/* In LLVM this is added as a command-line argument macro. */
#define LLVM_ENABLE_ONDISK_CAS 1

#endif // CASKIT_LLVM_PREFIX_H
