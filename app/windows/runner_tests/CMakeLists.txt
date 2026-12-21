# Unit tests of the runner's display-free logic. Not part of the app build:
#   cmake -S app/windows/runner_tests -B <dir> && cmake --build <dir>
#   <dir>/Debug/runner_tests.exe
cmake_minimum_required(VERSION 3.14)
project(runner_tests LANGUAGES CXX)
set(CMAKE_CXX_STANDARD 17)
add_executable(runner_tests frame_gate_test.cpp popup_nav_test.cpp
               popup_place_test.cpp window_state_test.cpp
               module_path_test.cpp edge_snap_test.cpp
               display_geometry_test.cpp)
target_include_directories(runner_tests PRIVATE ../runner)
