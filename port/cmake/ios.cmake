# iOS/iPadOS: arm64 device build with the Makefiles generator.
# CMAKE_SYSTEM_NAME stays Darwin on purpose: CMAKE_SYSTEM_NAME=iOS forces the Xcode
# generator, which the ExternalProject recipes (FFmpeg, GameNetworkingSockets) do not use.
# The iOS-ness comes from the iphoneos sysroot; port/CMakeLists.txt derives MEDECOMP_IOS from it.

set(CMAKE_SYSTEM_NAME Darwin)

get_filename_component(_medecomp_root ${CMAKE_CURRENT_LIST_DIR}/../.. ABSOLUTE)
if(NOT MEDECOMP_IOS_MIN)
    set(MEDECOMP_IOS_MIN 14.0 CACHE STRING "Самая старая iOS/iPadOS")
endif()
if(NOT MEDECOMP_IOS_SYSROOT)
    set(MEDECOMP_IOS_SYSROOT ${_medecomp_root}/build/ios/sysroot CACHE PATH
        "Статические библиотеки порта (ios/deps.sh)")
endif()
execute_process(COMMAND xcrun --sdk iphoneos --show-sdk-path
    OUTPUT_VARIABLE _medecomp_ios_sdk OUTPUT_STRIP_TRAILING_WHITESPACE ERROR_QUIET)
if(NOT _medecomp_ios_sdk OR NOT EXISTS ${_medecomp_ios_sdk})
    message(FATAL_ERROR "Нет SDK iphoneos: нужны Xcode или его инструменты командной строки (xcrun --sdk iphoneos --show-sdk-path)")
endif()
if(NOT EXISTS ${MEDECOMP_IOS_SYSROOT}/lib/pkgconfig)
    message(FATAL_ERROR "Нет библиотек порта в ${MEDECOMP_IOS_SYSROOT}: ios/deps.sh")
endif()
list(APPEND CMAKE_TRY_COMPILE_PLATFORM_VARIABLES MEDECOMP_IOS_MIN MEDECOMP_IOS_SYSROOT)

set(MEDECOMP_IOS_TOOLCHAIN ON CACHE INTERNAL "Сборка под iOS (port/cmake/ios.cmake)")
set(CMAKE_SYSTEM_PROCESSOR arm64)
set(CMAKE_OSX_SYSROOT ${_medecomp_ios_sdk} CACHE PATH "SDK iPhoneOS")
set(CMAKE_OSX_ARCHITECTURES arm64 CACHE STRING "")
set(CMAKE_OSX_DEPLOYMENT_TARGET ${MEDECOMP_IOS_MIN} CACHE STRING "")
# Linking a probe executable against the device SDK wants a signing identity; a static
# library probe needs none, and port_stubs.py does its own probe link with real flags.
set(CMAKE_TRY_COMPILE_TARGET_TYPE STATIC_LIBRARY)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

set(CMAKE_FIND_ROOT_PATH ${MEDECOMP_IOS_SYSROOT} ${_medecomp_ios_sdk})
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)

set(ENV{PKG_CONFIG_LIBDIR} ${MEDECOMP_IOS_SYSROOT}/lib/pkgconfig:${MEDECOMP_IOS_SYSROOT}/share/pkgconfig)
set(ENV{PKG_CONFIG_PATH} "")
set(ENV{PKG_CONFIG_SYSROOT_DIR} "")
