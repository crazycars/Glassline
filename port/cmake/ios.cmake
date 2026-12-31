# iOS/iPadOS: arm64 device build with the Makefiles generator.
# CMAKE_SYSTEM_NAME stays Darwin on purpose: CMAKE_SYSTEM_NAME=iOS forces the Xcode
# generator, which the ExternalProject recipes (FFmpeg, GameNetworkingSockets) do not use.
# The iOS-ness comes from the iphoneos sysroot; port/CMakeLists.txt derives MEDECOMP_IOS from it.

set(CMAKE_SYSTEM_NAME Darwin)

get_filename_component(_medecomp_root ${CMAKE_CURRENT_LIST_DIR}/../.. ABSOLUTE)
if(NOT MEDECOMP_IOS_MIN)
    set(MEDECOMP_IOS_MIN 14.0 CACHE STRING "Самая старая iOS/iPadOS")
endif()
if(NOT MEDECOMP_IOS_SDKNAME)
    set(MEDECOMP_IOS_SDKNAME iphoneos CACHE STRING "iphoneos (устройства) или iphonesimulator (смоук-тест в CI)")
endif()
if(NOT MEDECOMP_IOS_SYSROOT)
    if(MEDECOMP_IOS_SDKNAME STREQUAL "iphoneos")
        set(MEDECOMP_IOS_SYSROOT ${_medecomp_root}/build/ios/sysroot CACHE PATH
            "Статические библиотеки порта (ios/deps.sh)")
    else()
        set(MEDECOMP_IOS_SYSROOT ${_medecomp_root}/build/ios/sysroot-sim CACHE PATH
            "Статические библиотеки порта для симулятора (ios/deps.sh iphonesimulator)")
    endif()
endif()
execute_process(COMMAND xcrun --sdk ${MEDECOMP_IOS_SDKNAME} --show-sdk-path
    OUTPUT_VARIABLE _medecomp_ios_sdk OUTPUT_STRIP_TRAILING_WHITESPACE ERROR_QUIET)
if(NOT _medecomp_ios_sdk OR NOT EXISTS ${_medecomp_ios_sdk})
    message(FATAL_ERROR "Нет SDK ${MEDECOMP_IOS_SDKNAME}: нужны Xcode или его инструменты командной строки (xcrun --sdk ${MEDECOMP_IOS_SDKNAME} --show-sdk-path)")
endif()
if(NOT EXISTS ${MEDECOMP_IOS_SYSROOT}/lib/pkgconfig)
    message(FATAL_ERROR "Нет библиотек порта в ${MEDECOMP_IOS_SYSROOT}: ios/deps.sh")
endif()
list(APPEND CMAKE_TRY_COMPILE_PLATFORM_VARIABLES MEDECOMP_IOS_MIN MEDECOMP_IOS_SYSROOT)

set(MEDECOMP_IOS_TOOLCHAIN ON CACHE INTERNAL "Сборка под iOS (port/cmake/ios.cmake)")
if(NOT MEDECOMP_IOS_ARCH)
    set(MEDECOMP_IOS_ARCH arm64 CACHE STRING "arm64 (устройства и arm64-симулятор) или x86_64 (симулятор на Intel)")
endif()
set(CMAKE_SYSTEM_PROCESSOR ${MEDECOMP_IOS_ARCH})
set(CMAKE_OSX_SYSROOT ${_medecomp_ios_sdk} CACHE PATH "SDK iPhoneOS/iPhoneSimulator")
set(CMAKE_OSX_ARCHITECTURES ${MEDECOMP_IOS_ARCH} CACHE STRING "")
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
