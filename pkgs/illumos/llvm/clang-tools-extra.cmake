# clang-tools-extra.cmake -- the top-level CMakeLists.txt for building clang-tools-extra on its own against an installed
# llvm and clang (./parts.nix clang-tools copies it to <src>/_cte/CMakeLists.txt). Upstream builds clang-tools-extra only
# inside clang's tree (clang/tools/CMakeLists.txt add_llvm_external_project), so this file does what clang's standalone
# mode and lldb's cmake/modules/LLDBStandalone.cmake do: load LLVM's and clang's cmake packages and their helper modules,
# then add the clang-tools-extra directory.
cmake_minimum_required(VERSION 3.20.0)
set(LLVM_COMMON_CMAKE_UTILS "${CMAKE_CURRENT_SOURCE_DIR}/../cmake")
include(${LLVM_COMMON_CMAKE_UTILS}/Modules/CMakePolicy.cmake NO_POLICY_SCOPE)
project(ClangToolsExtra C CXX)

set(CMAKE_CXX_STANDARD 17 CACHE STRING "C++ standard to conform to")
set(CMAKE_CXX_STANDARD_REQUIRED YES)
set(CMAKE_CXX_EXTENSIONS NO)

# The monorepo's shared modules, then the installed LLVM and clang packages (LLVM_DIR and Clang_DIR come from the
# command line) and their helper modules: AddLLVM, TableGen, HandleLLVMOptions and AddClang.
list(APPEND CMAKE_MODULE_PATH "${LLVM_COMMON_CMAKE_UTILS}/Modules")
find_package(LLVM REQUIRED CONFIG NO_CMAKE_FIND_ROOT_PATH)
find_package(Clang REQUIRED CONFIG NO_CMAKE_FIND_ROOT_PATH)
list(APPEND CMAKE_MODULE_PATH "${LLVM_CMAKE_DIR}" "${CLANG_CMAKE_DIR}")

# What clang's CMakeLists.txt sets in its standalone mode before it adds its tools.
set(CLANG_BUILT_STANDALONE TRUE)
set(LLVM_MAIN_SRC_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../llvm" CACHE PATH "Path to LLVM source tree")
set(LLVM_RUNTIME_OUTPUT_INTDIR "${CMAKE_BINARY_DIR}/bin")
set(LLVM_LIBRARY_OUTPUT_INTDIR "${CMAKE_BINARY_DIR}/lib")
set(LLVM_SHLIB_OUTPUT_INTDIR "${LLVM_LIBRARY_OUTPUT_INTDIR}")
separate_arguments(LLVM_DEFINITIONS_LIST NATIVE_COMMAND ${LLVM_DEFINITIONS})
add_definitions(${LLVM_DEFINITIONS_LIST})
list(APPEND CMAKE_REQUIRED_DEFINITIONS ${LLVM_DEFINITIONS_LIST})
include(AddLLVM)
include(TableGen)
include(HandleLLVMOptions)
include(AddClang)
# As clang's own CMakeLists.txt: every directory sees the headers it generates (clang-tidy's Confusables.inc).
set(CMAKE_INCLUDE_CURRENT_DIR ON)
include_directories(${LLVM_INCLUDE_DIRS} ${CLANG_INCLUDE_DIRS})
link_directories("${LLVM_LIBRARY_DIR}")
set(CMAKE_RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/bin")
set(CMAKE_LIBRARY_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/lib")
set(CMAKE_ARCHIVE_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/lib")

# Targets the tools DEPEND on that only exist inside clang's own tree: they generate headers (Options.inc, Checkers.inc)
# and copy the resource headers, all of which the installed clang already holds. omp_gen and clang-tablegen-targets
# come from the LLVM and Clang packages.
foreach(t ClangDriverOptions ClangSACheckers clang-resource-headers)
  if(NOT TARGET ${t})
    add_custom_target(${t})
  endif()
endforeach()

add_subdirectory("${CMAKE_CURRENT_SOURCE_DIR}/../clang-tools-extra" "${CMAKE_BINARY_DIR}/clang-tools-extra")
