cmake_minimum_required(VERSION 3.20)
project(gbvideo_spike CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>") # no MSVC runtime DLL needed in the game folder

add_library(gbvideo_spike SHARED spike.cpp)
