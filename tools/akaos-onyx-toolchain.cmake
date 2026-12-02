set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR x86_64)
set(CMAKE_TRY_COMPILE_TARGET_TYPE STATIC_LIBRARY)

set(AKAOS_PROJECT_ROOT "${CMAKE_CURRENT_LIST_DIR}/..")
get_filename_component(AKAOS_PROJECT_ROOT "${AKAOS_PROJECT_ROOT}" ABSOLUTE)
set(AKAOS_BUILD_DIR "${AKAOS_PROJECT_ROOT}/build")
set(AKAOS_SYSROOT "${AKAOS_BUILD_DIR}/upstream-sysroot/graphics-x86_64")
set(AKAOS_CXX_RUNTIME "${AKAOS_BUILD_DIR}/cxx-runtime/llvm-21.1.8/x86_64")

set(CMAKE_C_COMPILER clang)
set(CMAKE_CXX_COMPILER clang++)
set(CMAKE_C_COMPILER_TARGET x86_64-unknown-none-elf)
set(CMAKE_CXX_COMPILER_TARGET x86_64-unknown-none-elf)
set(CMAKE_AR llvm-ar)
set(CMAKE_RANLIB llvm-ranlib)
set(CMAKE_STRIP llvm-strip)
set(CMAKE_OBJDUMP llvm-objdump)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(CMAKE_DL_LIBS "")
set(CMAKE_HAVE_LIBC_PTHREAD 1)
set(CMAKE_THREAD_LIBS_INIT "")
set(CMAKE_USE_PTHREADS_INIT TRUE)
set(THREADS_PREFER_PTHREAD_FLAG OFF)

set(AKAOS_INC_SDK "${AKAOS_PROJECT_ROOT}/sdk/include")
set(AKAOS_INC_LIBC "${AKAOS_PROJECT_ROOT}/userspace/libc/include")
set(AKAOS_INC_SHIM "${AKAOS_PROJECT_ROOT}/xscore/include/shim")
set(AKAOS_INC_CXX "${AKAOS_CXX_RUNTIME}/include/c++/v1")
set(AKAOS_INC_SYS_LOCAL "${AKAOS_SYSROOT}/usr/local/include")
set(AKAOS_INC_SYS_USR "${AKAOS_SYSROOT}/usr/include")
if(DEFINED ENV{AKAOS_EXT4_ROOT} AND EXISTS "$ENV{AKAOS_EXT4_ROOT}/cxx/include/c++/v1")
    set(AKAOS_INC_SDK "$ENV{AKAOS_EXT4_ROOT}/sdk/include")
    set(AKAOS_INC_LIBC "$ENV{AKAOS_EXT4_ROOT}/libc/include")
    set(AKAOS_INC_SHIM "$ENV{AKAOS_EXT4_ROOT}/shim")
    set(AKAOS_INC_CXX "$ENV{AKAOS_EXT4_ROOT}/cxx/include/c++/v1")
    set(AKAOS_INC_SYS_LOCAL "$ENV{AKAOS_EXT4_ROOT}/sys/usr/local/include")
    set(AKAOS_INC_SYS_USR "$ENV{AKAOS_EXT4_ROOT}/sys/usr/include")
endif()

if(DEFINED ENV{AKAOS_LLVM_RESOURCE_DIR} AND EXISTS "$ENV{AKAOS_LLVM_RESOURCE_DIR}")
    set(AKAOS_CLANG_INC "$ENV{AKAOS_LLVM_RESOURCE_DIR}")
else()
    execute_process(
        COMMAND clang -print-resource-dir
        OUTPUT_VARIABLE _akaos_clang_res_dir
        OUTPUT_STRIP_TRAILING_WHITESPACE
        RESULT_VARIABLE _akaos_clang_res_rc
    )
    if(_akaos_clang_res_rc EQUAL 0 AND EXISTS "${_akaos_clang_res_dir}/include")
        set(AKAOS_CLANG_INC "${_akaos_clang_res_dir}/include")
    else()
        set(AKAOS_CLANG_INC "/usr/lib/llvm-21/lib/clang/21/include")
    endif()
endif()

string(JOIN " " AKAOS_TARGET_FLAGS
    "-ffreestanding -fno-builtin -fstack-protector-strong -D_FORTIFY_SOURCE=2"
    "-D__AKAOS__ -D__linux__ -D__linux -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE"
    "-I${AKAOS_INC_SDK} -I${AKAOS_INC_LIBC}"
    "-I${AKAOS_INC_SHIM}"
    "-isystem ${AKAOS_INC_SYS_LOCAL} -isystem ${AKAOS_INC_SYS_USR}")
set(CMAKE_C_FLAGS_INIT
    "-nostdinc -idirafter ${AKAOS_CLANG_INC} ${AKAOS_TARGET_FLAGS}")
string(JOIN " " AKAOS_CXX_FLAGS
    "-nostdinc -nostdinc++ -I${AKAOS_INC_CXX}"
    "-D_LIBCPP_PROVIDES_DEFAULT_RUNE_TABLE -idirafter ${AKAOS_CLANG_INC}"
    "${AKAOS_TARGET_FLAGS} -fhosted -fexceptions -frtti")
set(CMAKE_CXX_FLAGS_INIT "${AKAOS_CXX_FLAGS}")

string(JOIN " " AKAOS_LINK_FLAGS
    "-nostdlib -fuse-ld=lld -Wl,--no-as-needed -Wl,--dynamic-linker=/lib/ld-akaos.so"
    "-Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-s -Wl,--strip-all"
    "-L${AKAOS_SYSROOT}/usr/local/lib -L${AKAOS_SYSROOT}/usr/lib"
    "-L${AKAOS_BUILD_DIR} -L${AKAOS_CXX_RUNTIME}"
    "${AKAOS_BUILD_DIR}/libc++.so.1 ${AKAOS_BUILD_DIR}/libc++abi.so.1"
    "${AKAOS_BUILD_DIR}/libunwind.so.1 ${AKAOS_BUILD_DIR}/libm.so.6"
    "${AKAOS_BUILD_DIR}/libc.so.6 ${AKAOS_CXX_RUNTIME}/libakaos-compiler-builtins.a")
set(CMAKE_EXE_LINKER_FLAGS_INIT
    "${AKAOS_LINK_FLAGS} -pie ${AKAOS_BUILD_DIR}/user-dynamic-crt0.o")
set(CMAKE_SHARED_LINKER_FLAGS_INIT "${AKAOS_LINK_FLAGS}")
set(CMAKE_MODULE_LINKER_FLAGS_INIT "${AKAOS_LINK_FLAGS}")

set(CMAKE_FIND_ROOT_PATH
    "${AKAOS_SYSROOT}"
    "${AKAOS_BUILD_DIR}"
    "${AKAOS_CXX_RUNTIME}")
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
set(CMAKE_PREFIX_PATH
    "${AKAOS_SYSROOT}/usr"
    "${AKAOS_SYSROOT}/usr/local"
    "${AKAOS_BUILD_DIR}")
