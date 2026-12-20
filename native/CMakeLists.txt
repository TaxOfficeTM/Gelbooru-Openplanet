cmake_minimum_required(VERSION 3.20)
project(gbvideo C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
# Matches the x64-windows-static-md vcpkg triplet: FFmpeg linked statically, MSVC runtime as DLL
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>DLL")

find_package(FFMPEG REQUIRED)

add_library(gbvideo SHARED src/gbvideo.cpp src/player.cpp src/audio.cpp)
target_include_directories(gbvideo PRIVATE ${FFMPEG_INCLUDE_DIRS} third_party)
target_link_directories(gbvideo PRIVATE ${FFMPEG_LIBRARY_DIRS})
target_link_libraries(gbvideo PRIVATE ${FFMPEG_LIBRARIES})
target_compile_options(gbvideo PRIVATE /W3 /utf-8)
target_compile_definitions(gbvideo PRIVATE NOMINMAX WIN32_LEAN_AND_MEAN)

# Command-line test that drives the DLL outside the game
add_executable(gbv_test test/test_cli.cpp)
target_link_libraries(gbv_test PRIVATE gbvideo)
