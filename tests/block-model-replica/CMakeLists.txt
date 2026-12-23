cmake_minimum_required(VERSION 3.21)
project(blockchain_ui_block_model_replica_test LANGUAGES CXX)

# BlockModel through a Qt Remote Objects replica, as Basecamp shows it, while blocks stream in.
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)
find_package(Qt6 REQUIRED COMPONENTS Core RemoteObjects Test)

set(SRC ${CMAKE_CURRENT_SOURCE_DIR}/../../src)
add_executable(block_model_replica_test
    block_model_replica_test.cpp
    ${SRC}/BlockModel.h
    ${SRC}/BlockModel.cpp)
target_include_directories(block_model_replica_test PRIVATE ${SRC})
target_compile_options(block_model_replica_test PRIVATE -Wall -Wextra -Werror)
target_link_libraries(block_model_replica_test PRIVATE Qt6::Core Qt6::RemoteObjects Qt6::Test)
