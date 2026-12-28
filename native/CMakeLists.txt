# The native code as a library of its own, for Windows, Linux and Android. On
# Apple devices, the Xcode project compiles the same files into the app.
cmake_minimum_required(VERSION 3.13)
project(pp_native LANGUAGES C CXX)

add_library(pp_native SHARED
  "pp_js.c"
  "pp_text.cpp"
  "harfbuzz/harfbuzz.cc"
  "quickjs/dtoa.c"
  "quickjs/libregexp.c"
  "quickjs/libunicode.c"
  "quickjs/quickjs.c"
)

set_target_properties(pp_native PROPERTIES
  C_STANDARD 11
  C_VISIBILITY_PRESET hidden
  CXX_STANDARD 17
  CXX_VISIBILITY_PRESET hidden
  VISIBILITY_INLINES_HIDDEN ON
)
target_compile_definitions(pp_native PRIVATE HB_LEAN _GNU_SOURCE)

# Scripts and long texts are far too slow without optimization, even while
# debugging. Warnings about code from others help nobody.
if(MSVC)
  target_compile_definitions(pp_native PRIVATE
    NOMINMAX WIN32_LEAN_AND_MEAN _CRT_SECURE_NO_WARNINGS)
  target_compile_options(pp_native PRIVATE
    /J /utf-8 /w $<$<COMPILE_LANGUAGE:C>:/experimental:c11atomics>
    $<$<COMPILE_LANGUAGE:CXX>:/bigobj>)
else()
  target_compile_options(pp_native PRIVATE -O2 -funsigned-char -w)
  target_link_options(pp_native PRIVATE -Wl,--no-undefined)
  target_link_libraries(pp_native PRIVATE m)
endif()
